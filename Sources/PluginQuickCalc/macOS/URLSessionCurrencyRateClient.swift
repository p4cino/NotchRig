#if os(macOS)
  import Foundation
  import NotchHTTP
  import Synchronization

  /// Ephemeral, redirect-refusing, size-capped HTTPS client for `api.frankfurter.dev`.
  ///
  /// Keeps no cookies, cache, or credentials. Cancels and invalidates the underlying session on
  /// completion and in `cancelAll()`.
  final class URLSessionCurrencyRateClient: CurrencyRateHTTPClient, Sendable {
    private let activeTransfer = Mutex<NotchHTTPTransferHandle?>(nil)

    func send(_ request: URLRequest, maxBytes: Int) async throws -> (Data, HTTPURLResponse) {
      let handle = NotchHTTPTransferHandle()
      activeTransfer.withLock { $0 = handle }
      defer {
        activeTransfer.withLock { current in
          if current === handle {
            current = nil
          }
        }
      }

      let policy = NotchHTTPPolicy(
        redirectPolicy: .refuse,
        maxResponseBytes: maxBytes,
        requestTimeout: 15,
        resourceTimeout: 20,
        waitsForConnectivity: false,
        ignoreRemoteCache: true
      )

      do {
        return try await NotchHTTPClient.send(
          request,
          policy: policy,
          transfer: handle,
          invalidateOnFinish: true
        )
      } catch NotchHTTPError.invalidResponse {
        throw CurrencyError.invalidResponse
      } catch NotchHTTPError.responseTooLarge {
        throw CurrencyError.responseTooLarge
      }
    }

    func cancelAll() {
      let handle = activeTransfer.withLock { current -> NotchHTTPTransferHandle? in
        defer { current = nil }
        return current
      }
      handle?.cancel()
    }
  }
#endif
