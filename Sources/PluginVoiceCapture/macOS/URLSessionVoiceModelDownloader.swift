#if os(macOS)
  import Darwin
  import Foundation
  import Synchronization

  /// Ephemeral, HTTPS-only `URLSession` downloader that validates every redirect hop against
  /// `VoiceModelRedirectPolicy`, streams bytes straight to disk without buffering the model in RAM,
  /// and enforces `model.exactBytes` as a hard cap.
  final class URLSessionVoiceModelDownloader: VoiceModelDownloader, Sendable {
    private static let progressStepBytes: Int64 = 256 * 1024

    private struct ActiveTransfer: Sendable {
      let token: UUID
      let session: URLSession
      let delegate: StreamDelegate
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

      let config = URLSessionConfiguration.ephemeral
      config.urlCache = nil
      config.httpCookieStorage = nil
      config.httpShouldSetCookies = false
      config.urlCredentialStorage = nil
      config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
      config.timeoutIntervalForRequest = 60
      config.timeoutIntervalForResource = 1800
      config.waitsForConnectivity = false
      config.tlsMinimumSupportedProtocolVersion = .TLSv12

      let queue = OperationQueue()
      queue.name = "dev.notchhub.voice-capture.model-download"
      queue.maxConcurrentOperationCount = 1

      var request = URLRequest(url: model.downloadURL)
      request.httpMethod = "GET"
      request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
      request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData

      let transferID = model.id
      let token = UUID()
      let delegate = StreamDelegate(
        model: model,
        destinationPartURL: destinationPartURL,
        onProgress: onProgress
      )
      let session = URLSession(configuration: config, delegate: delegate, delegateQueue: queue)
      let transfer = ActiveTransfer(token: token, session: session, delegate: delegate)

      let alreadyCancelled = activeTransfers.withLock { transfers -> Bool in
        if Task.isCancelled { return true }
        transfers[transferID] = transfer
        return false
      }

      if alreadyCancelled {
        session.invalidateAndCancel()
        delegate.finishIfPending(with: .failure(VoiceModelError.cancelled))
        throw VoiceModelError.cancelled
      }

      defer {
        _ = activeTransfers.withLock { transfers in
          if transfers[transferID]?.token == token {
            return transfers.removeValue(forKey: transferID)
          }
          return nil
        }
        session.finishTasksAndInvalidate()
      }

      try await withTaskCancellationHandler {
        try await delegate.perform(session: session, request: request)
      } onCancel: {
        cancel(modelID: transferID, token: token)
      }
    }

    func cancel(modelID: String) {
      let removed = activeTransfers.withLock { $0.removeValue(forKey: modelID) }
      guard let removed else { return }
      removed.session.invalidateAndCancel()
      removed.delegate.finishIfPending(with: .failure(VoiceModelError.cancelled))
    }

    private func cancel(modelID: String, token: UUID) {
      let removed = activeTransfers.withLock { transfers -> ActiveTransfer? in
        guard transfers[modelID]?.token == token else { return nil }
        return transfers.removeValue(forKey: modelID)
      }
      guard let removed else { return }
      removed.session.invalidateAndCancel()
      removed.delegate.finishIfPending(with: .failure(VoiceModelError.cancelled))
    }

    /// Serializes URLSession callbacks on a single-threaded `OperationQueue` while guarding
    /// cross-thread cancellation and continuation completion under `Mutex`.
    private final class StreamDelegate: NSObject, URLSessionDataDelegate, Sendable {
      private struct State: Sendable {
        var fd: Int32 = -1
        var bytesWritten: Int64 = 0
        var lastReportedBytes: Int64 = 0
        var terminalError: VoiceModelError?
        var didComplete = false
        var continuation: CheckedContinuation<Void, any Error>?
      }

      private let model: VoiceModelSpec
      private let destinationPartURL: URL
      private let onProgress: @Sendable (_ bytesReceived: Int64) -> Void
      private let state = Mutex(State())

      init(
        model: VoiceModelSpec,
        destinationPartURL: URL,
        onProgress: @escaping @Sendable (_ bytesReceived: Int64) -> Void
      ) {
        self.model = model
        self.destinationPartURL = destinationPartURL
        self.onProgress = onProgress
      }

      func perform(session: URLSession, request: URLRequest) async throws {
        try await withCheckedThrowingContinuation {
          (continuation: CheckedContinuation<Void, any Error>) in
          let earlyError: VoiceModelError? = state.withLock { s in
            if s.didComplete {
              return s.terminalError ?? .cancelled
            }
            s.continuation = continuation
            return nil
          }
          if let earlyError {
            continuation.resume(throwing: earlyError)
            return
          }
          let task = session.dataTask(with: request)
          task.resume()
        }
      }

      func finishIfPending(with result: Result<Void, VoiceModelError>) {
        let continuation = state.withLock { s -> CheckedContinuation<Void, any Error>? in
          if s.fd >= 0 {
            close(s.fd)
            s.fd = -1
          }
          if case .failure(let error) = result, s.terminalError == nil {
            s.terminalError = error
          }
          guard !s.didComplete else { return nil }
          s.didComplete = true
          let cont = s.continuation
          s.continuation = nil
          return cont
        }
        guard let continuation else { return }
        switch result {
        case .success:
          continuation.resume(returning: ())
        case .failure(let error):
          continuation.resume(throwing: error)
        }
      }

      func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
      ) {
        guard let nextURL = request.url, VoiceModelRedirectPolicy.isAllowedDownloadURL(nextURL)
        else {
          let host = request.url?.host ?? "unknown"
          failAndCancel(.redirectRejected(host), session: session, task: task)
          completionHandler(nil)
          return
        }

        // Preserve identity encoding and strip any implicit credentials/cookies on redirect.
        var sanitized = URLRequest(url: nextURL)
        sanitized.httpMethod = "GET"
        sanitized.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        sanitized.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        completionHandler(sanitized)
      }

      func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
      ) {
        guard let http = response as? HTTPURLResponse else {
          failAndCancel(
            .network("Unexpected non-HTTP response."),
            session: session,
            task: dataTask
          )
          completionHandler(.cancel)
          return
        }

        if let finalURL = http.url, !VoiceModelRedirectPolicy.isAllowedDownloadURL(finalURL) {
          failAndCancel(
            .redirectRejected(finalURL.host ?? "unknown"),
            session: session,
            task: dataTask
          )
          completionHandler(.cancel)
          return
        }

        guard http.statusCode == 200 else {
          failAndCancel(.httpStatus(http.statusCode), session: session, task: dataTask)
          completionHandler(.cancel)
          return
        }

        let expectedLength = http.expectedContentLength
        if expectedLength != NSURLSessionTransferSizeUnknown && expectedLength != model.exactBytes {
          failAndCancel(
            .sizeMismatch(expected: model.exactBytes, actual: expectedLength),
            session: session,
            task: dataTask
          )
          completionHandler(.cancel)
          return
        }

        let fd = open(
          destinationPartURL.path,
          O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
          0o600
        )
        guard fd >= 0 else {
          let err: VoiceModelError =
            errno == EEXIST
            ? .fileIO("Temporary download file already exists.")
            : .fileIO(String(cString: strerror(errno)))
          failAndCancel(err, session: session, task: dataTask)
          completionHandler(.cancel)
          return
        }
        _ = fchmod(fd, 0o600)

        let shouldCancel = state.withLock { s -> Bool in
          if s.terminalError != nil || s.didComplete {
            close(fd)
            return true
          }
          s.fd = fd
          return false
        }
        if shouldCancel {
          completionHandler(.cancel)
        } else {
          completionHandler(.allow)
        }
      }

      func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive data: Data
      ) {
        guard !data.isEmpty else { return }

        enum ChunkAction {
          case ok(reportBytes: Int64?)
          case ignore
          case fail(VoiceModelError)
        }

        let action = state.withLock { s -> ChunkAction in
          guard s.terminalError == nil, !s.didComplete, s.fd >= 0 else { return .ignore }
          let nextTotal = s.bytesWritten &+ Int64(data.count)
          guard nextTotal >= s.bytesWritten, nextTotal <= model.exactBytes else {
            let err = VoiceModelError.sizeMismatch(expected: model.exactBytes, actual: nextTotal)
            s.terminalError = err
            close(s.fd)
            s.fd = -1
            return .fail(err)
          }

          let wrote = data.withUnsafeBytes { bytes -> Bool in
            guard let base = bytes.baseAddress else { return true }
            return WhisperTempFileManager.writeAll(fd: s.fd, buffer: base, count: bytes.count)
          }
          guard wrote else {
            let err = VoiceModelError.fileIO("Failed writing downloaded data to disk.")
            s.terminalError = err
            close(s.fd)
            s.fd = -1
            return .fail(err)
          }

          s.bytesWritten = nextTotal
          if nextTotal - s.lastReportedBytes >= URLSessionVoiceModelDownloader.progressStepBytes
            || nextTotal == model.exactBytes
          {
            s.lastReportedBytes = nextTotal
            return .ok(reportBytes: nextTotal)
          }
          return .ok(reportBytes: nil)
        }

        switch action {
        case .ok(let reportBytes):
          if let reportBytes { onProgress(reportBytes) }
        case .ignore:
          break
        case .fail(let error):
          dataTask.cancel()
          session.invalidateAndCancel()
          finishIfPending(with: .failure(error))
        }
      }

      func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: (any Error)?
      ) {
        let outcome = state.withLock { s -> Result<Void, VoiceModelError> in
          if s.fd >= 0 {
            close(s.fd)
            s.fd = -1
          }
          if let recorded = s.terminalError {
            return .failure(recorded)
          }
          if let error {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
              return .failure(.cancelled)
            }
            return .failure(.network(error.localizedDescription))
          }
          if s.bytesWritten != model.exactBytes {
            return .failure(.sizeMismatch(expected: model.exactBytes, actual: s.bytesWritten))
          }
          return .success(())
        }
        finishIfPending(with: outcome)
      }

      private func failAndCancel(
        _ error: VoiceModelError,
        session: URLSession,
        task: URLSessionTask
      ) {
        state.withLock { s in
          if s.terminalError == nil {
            s.terminalError = error
          }
          if s.fd >= 0 {
            close(s.fd)
            s.fd = -1
          }
        }
        task.cancel()
        session.invalidateAndCancel()
        finishIfPending(with: .failure(error))
      }
    }
  }
#endif
