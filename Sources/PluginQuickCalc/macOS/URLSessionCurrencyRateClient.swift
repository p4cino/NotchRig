#if os(macOS)
  import Foundation
  import Synchronization

  /// Ephemeral, redirect-refusing, size-capped HTTPS client for `api.frankfurter.dev`.
  ///
  /// Keeps no cookies, cache, or credentials. Always calls `invalidateAndCancel()` on completion
  /// and in `cancelAll()` so `URLSession` never leaks its delegate retain cycle.
  final class URLSessionCurrencyRateClient: CurrencyRateHTTPClient, Sendable {
    private let activeSession = Mutex<URLSession?>(nil)

    func send(_ request: URLRequest, maxBytes: Int) async throws -> (Data, HTTPURLResponse) {
      let configuration = URLSessionConfiguration.ephemeral
      configuration.timeoutIntervalForRequest = 15
      configuration.timeoutIntervalForResource = 20
      configuration.waitsForConnectivity = false
      configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
      configuration.httpCookieStorage = nil
      configuration.urlCache = nil
      configuration.urlCredentialStorage = nil
      configuration.httpShouldSetCookies = false

      let session = URLSession(
        configuration: configuration, delegate: RedirectRefuser(), delegateQueue: nil)
      activeSession.withLock { $0 = session }
      defer {
        activeSession.withLock { current in
          if current === session {
            current = nil
          }
        }
        session.invalidateAndCancel()
      }

      let (bytes, response) = try await session.bytes(for: request)
      guard let httpResponse = response as? HTTPURLResponse else {
        throw CurrencyError.invalidResponse
      }
      // Chunked responses report expectedContentLength == -1, which is bounded during streaming.
      if httpResponse.expectedContentLength > Int64(maxBytes) {
        throw CurrencyError.responseTooLarge
      }

      var data = Data()
      for try await byte in bytes {
        data.append(byte)
        if data.count > maxBytes {
          throw CurrencyError.responseTooLarge
        }
      }
      return (data, httpResponse)
    }

    func cancelAll() {
      let session = activeSession.withLock { current -> URLSession? in
        defer { current = nil }
        return current
      }
      session?.invalidateAndCancel()
    }
  }

  private final class RedirectRefuser: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
      _ session: URLSession,
      task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest,
      completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
      completionHandler(nil)
    }
  }
#endif
