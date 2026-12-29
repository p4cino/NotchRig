#if os(macOS)
  import Foundation
  import NotchHTTP
  import Synchronization

  /// Ephemeral, redirect-refusing, response-size-capped client with synchronous `cancelAll()`.
  final class URLSessionCloudUploadHTTPClient: CloudUploadHTTPClient, Sendable {
    private let activeTransfers = Mutex<[UUID: NotchHTTPTransferHandle]>([:])

    deinit {
      cancelAll()
    }

    func send(
      _ request: URLRequest,
      body: Data,
      maxResponseBytes: Int
    ) async throws -> (Data, HTTPURLResponse) {
      // Defense-in-depth: enforce pinned HTTPS hosts (and no port/trailing dot) at transport layer.
      guard
        CloudUploadHTTPSecurity.isAllowedURL(
          request.url,
          allowedHosts: CloudUploadConstants.allAllowedHTTPHosts
        )
      else {
        throw CloudUploadError.blockedRequest
      }

      var uploadRequest = request
      uploadRequest.httpBody = body

      let policy = NotchHTTPPolicy(
        allowedHosts: CloudUploadConstants.allAllowedHTTPHosts,
        redirectPolicy: .refuse,
        maxResponseBytes: maxResponseBytes,
        requestTimeout: 60,
        resourceTimeout: 300,
        waitsForConnectivity: false
      )

      let id = UUID()
      let handle = NotchHTTPTransferHandle()
      activeTransfers.withLock { $0[id] = handle }
      defer {
        _ = activeTransfers.withLock { $0.removeValue(forKey: id) }
      }

      do {
        let (data, response) = try await withTaskCancellationHandler {
          try await NotchHTTPClient.send(uploadRequest, policy: policy, transfer: handle)
        } onCancel: {
          handle.cancel()
        }
        guard
          CloudUploadHTTPSecurity.isAllowedURL(
            response.url,
            allowedHosts: CloudUploadConstants.allAllowedHTTPHosts
          )
        else {
          throw CloudUploadError.blockedRequest
        }
        return (data, response)
      } catch is CancellationError {
        throw CloudUploadError.cancelled
      } catch let error as URLError where error.code == .cancelled {
        throw CloudUploadError.cancelled
      } catch let error as CloudUploadError {
        throw error
      } catch let error as NotchHTTPError {
        switch error {
        case .insecureURL, .disallowedHost:
          throw CloudUploadError.blockedRequest
        case .responseTooLarge:
          throw CloudUploadError.responseTooLarge
        case .invalidResponse:
          throw CloudUploadError.unreadableResponse
        case .unavailable:
          throw CloudUploadError.network
        }
      } catch {
        // Drop raw transport error to avoid leaking URLs or headers.
        throw CloudUploadError.network
      }
    }

    func cancelAll() {
      let handles = activeTransfers.withLock { dict -> [NotchHTTPTransferHandle] in
        let values = Array(dict.values)
        dict.removeAll()
        return values
      }
      for handle in handles {
        handle.cancel()
      }
    }
  }
#endif
