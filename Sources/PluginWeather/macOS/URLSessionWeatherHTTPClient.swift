#if os(macOS)
  import Foundation

  /// Keeps no cookies, cache or credentials. Each request has its own session, so an idle plugin
  /// holds no connection. Every redirect is refused: Open-Meteo does not redirect, and following
  /// one could only lead somewhere the plugin did not mean to go.
  struct URLSessionWeatherHTTPClient: WeatherHTTPClient {
    /// Tests replace the network with `URLProtocol` stubs.
    var protocolClasses: [AnyClass]?

    init(protocolClasses: [AnyClass]? = nil) {
      self.protocolClasses = protocolClasses
    }

    func send(_ request: WeatherHTTPRequest, maxBytes: Int) async throws -> WeatherHTTPResponse {
      let configuration = URLSessionConfiguration.ephemeral
      configuration.timeoutIntervalForRequest = request.timeout
      configuration.timeoutIntervalForResource = request.timeout * 2
      configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
      configuration.waitsForConnectivity = false
      configuration.httpCookieStorage = nil
      configuration.httpShouldSetCookies = false
      configuration.urlCache = nil
      configuration.urlCredentialStorage = nil
      // A fixed set: the system would add the user's language list and its own agent string.
      configuration.httpAdditionalHeaders = nil
      if let protocolClasses { configuration.protocolClasses = protocolClasses }
      let session = URLSession(
        configuration: configuration, delegate: RedirectRefuser(), delegateQueue: nil)
      // Cancelling the surrounding task cancels the transfer, and this closes the socket.
      defer { session.invalidateAndCancel() }

      var urlRequest = URLRequest(url: request.url, timeoutInterval: request.timeout)
      urlRequest.httpMethod = "GET"
      urlRequest.httpShouldHandleCookies = false
      for (name, value) in request.headers {
        urlRequest.setValue(value, forHTTPHeaderField: name)
      }

      let (bytes, response) = try await session.bytes(for: urlRequest)
      guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
      // A server that announces too much is refused before a byte is read.
      if response.expectedContentLength > Int64(maxBytes) { throw WeatherError.responseTooLarge }
      var data = Data()
      for try await byte in bytes {
        data.append(byte)
        if data.count > maxBytes { throw WeatherError.responseTooLarge }
      }
      var headers: [String: String] = [:]
      for (key, value) in response.allHeaderFields {
        if let key = key as? String, let value = value as? String { headers[key] = value }
      }
      return WeatherHTTPResponse(
        status: response.statusCode, headers: headers, url: response.url, body: data)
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
