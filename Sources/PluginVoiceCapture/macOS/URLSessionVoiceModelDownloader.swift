#if os(macOS)
  import Foundation
  import NotchHTTP
  import Synchronization

  /// Ephemeral, HTTPS-only downloader that validates every redirect hop against
  /// `VoiceModelRedirectPolicy`, streams bytes straight to disk via `NotchHTTPClient.download`,
  /// and enforces `model.exactBytes` as a hard cap.
  final class URLSessionVoiceModelDownloader: VoiceModelDownloader, Sendable {
    private static let progressStepBytes: Int64 = 256 * 1024

    private struct ActiveTransfer: Sendable {
      let token: UUID
      let handle: NotchHTTPTransferHandle
    }

    private let activeTransfers = Mutex<[String: ActiveTransfer]>([:])

    func download(
      _ model: VoiceModelSpec,
      to destinationPartURL: URL,
      onProgress: @escaping @Sendable (_ bytesReceived: Int64) -> Void
    ) async throws {
      guard VoiceModelRedirectPolicy.isAllowedDownloadURL(model.downloadURL) else {
        throw VoiceModelError.invalidURL
      }

      var request = URLRequest(url: model.downloadURL)
      request.httpMethod = "GET"
      request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
      request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData

      let policy = NotchHTTPPolicy(
        requireHTTPS: true,
        rejectCredentialsInURL: true,
        redirectPolicy: .httpsOnly,
        maxResponseBytes: 0,
        requestTimeout: 60,
        resourceTimeout: 1800,
        waitsForConnectivity: false,
        ignoreRemoteCache: true
      )

      let transferID = model.id
      let token = UUID()
      let handle = NotchHTTPTransferHandle()
      let transfer = ActiveTransfer(token: token, handle: handle)

      let alreadyCancelled = activeTransfers.withLock { transfers -> Bool in
        if Task.isCancelled { return true }
        transfers[transferID] = transfer
        return false
      }
      if alreadyCancelled {
        handle.cancel()
        throw VoiceModelError.cancelled
      }

      defer {
        _ = activeTransfers.withLock { transfers in
          if transfers[transferID]?.token == token {
            return transfers.removeValue(forKey: transferID)
          }
          return nil
        }
      }

      do {
        _ = try await withTaskCancellationHandler {
          try await NotchHTTPClient.download(
            request,
            policy: policy,
            to: destinationPartURL,
            exactBytes: model.exactBytes,
            requiredStatusCode: 200,
            progressStepBytes: Self.progressStepBytes,
            transfer: handle,
            validateRedirect: { VoiceModelRedirectPolicy.isAllowedDownloadURL($0) },
            sanitizeRedirect: { nextURL in
              // Preserve identity encoding and strip any implicit credentials/cookies on redirect.
              var sanitized = URLRequest(url: nextURL)
              sanitized.httpMethod = "GET"
              sanitized.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
              sanitized.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
              return sanitized
            },
            onProgress: { bytesReceived, _ in
              onProgress(bytesReceived)
            }
          )
        } onCancel: {
          cancel(modelID: transferID, token: token)
        }
      } catch is CancellationError {
        throw VoiceModelError.cancelled
      } catch let error as URLError where error.code == .cancelled {
        throw VoiceModelError.cancelled
      } catch let error as NotchHTTPDownloadError {
        switch error {
        case .unexpectedStatusCode(let code):
          throw VoiceModelError.httpStatus(code)
        case .redirectRejected(let host):
          throw VoiceModelError.redirectRejected(host)
        case .sizeMismatch(let expected, let actual):
          throw VoiceModelError.sizeMismatch(expected: expected, actual: actual)
        case .fileAlreadyExists:
          throw VoiceModelError.fileIO("Temporary download file already exists.")
        case .fileIO(let message):
          throw VoiceModelError.fileIO(message)
        case .network(let message):
          throw VoiceModelError.network(message)
        }
      } catch let error as NotchHTTPError {
        switch error {
        case .insecureURL, .disallowedHost:
          throw VoiceModelError.invalidURL
        case .invalidResponse:
          throw VoiceModelError.network("Unexpected non-HTTP response.")
        case .responseTooLarge(let limit):
          throw VoiceModelError.sizeMismatch(expected: model.exactBytes, actual: Int64(limit))
        case .unavailable:
          throw VoiceModelError.network("Model downloads are unavailable on this platform.")
        }
      } catch {
        throw VoiceModelError.network(error.localizedDescription)
      }
    }

    func cancel(modelID: String) {
      let removed = activeTransfers.withLock { $0.removeValue(forKey: modelID) }
      removed?.handle.cancel()
    }

    private func cancel(modelID: String, token: UUID) {
      let removed = activeTransfers.withLock { transfers -> ActiveTransfer? in
        guard transfers[modelID]?.token == token else { return nil }
        return transfers.removeValue(forKey: modelID)
      }
      removed?.handle.cancel()
    }
  }
#endif
