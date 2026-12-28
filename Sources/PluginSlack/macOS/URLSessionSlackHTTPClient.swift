#if os(macOS)
  import Foundation

  /// Keeps no cookies, cache or credentials. Each request has its own session, so an idle plugin
  /// holds no connection. Redirects are refused: following one could send the token to another
  /// host.
  struct URLSessionSlackHTTPClient: SlackHTTPClient {
    func send(_ request: URLRequest, maxBytes: Int) async throws -> (Data, HTTPURLResponse) {
      let configuration = URLSessionConfiguration.ephemeral
      configuration.timeoutIntervalForRequest = 30
      configuration.timeoutIntervalForResource = 60
      configuration.httpCookieStorage = nil
      configuration.urlCache = nil
      configuration.urlCredentialStorage = nil
      configuration.httpShouldSetCookies = false
      let session = URLSession(
        configuration: configuration, delegate: RedirectRefuser(), delegateQueue: nil)
      defer { session.finishTasksAndInvalidate() }

      let (bytes, response) = try await session.bytes(for: request)
      guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
      // A server that announces too much is refused before a byte is read.
      if response.expectedContentLength > Int64(maxBytes) { throw SlackError.responseTooLarge }
      var data = Data()
      for try await byte in bytes {
        data.append(byte)
        if data.count > maxBytes { throw SlackError.responseTooLarge }
      }
      return (data, response)
    }
  }

  private final class RedirectRefuser: NSObject, URLSessionTaskDelegate {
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
