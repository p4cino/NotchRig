#if os(macOS)
  import Foundation
  import NotchHTTP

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
      var urlRequest = URLRequest(url: request.url, timeoutInterval: request.timeout)
      urlRequest.httpMethod = "GET"
      urlRequest.httpShouldHandleCookies = false
      for (name, value) in request.headers {
        urlRequest.setValue(value, forHTTPHeaderField: name)
      }

      let policy = NotchHTTPPolicy(
        redirectPolicy: .refuse,
        maxResponseBytes: maxBytes,
        requestTimeout: request.timeout,
        resourceTimeout: request.timeout * 2,
        waitsForConnectivity: false
      )

      let (data, response): (Data, HTTPURLResponse)
      do {
        (data, response) = try await NotchHTTPClient.send(
          urlRequest,
          policy: policy,
          invalidateOnFinish: true,
          protocolClasses: protocolClasses
        )
      } catch NotchHTTPError.responseTooLarge {
        throw WeatherError.responseTooLarge
      } catch NotchHTTPError.invalidResponse {
        throw URLError(.badServerResponse)
      }

      var headers: [String: String] = [:]
      for (key, value) in response.allHeaderFields {
        if let key = key as? String, let value = value as? String { headers[key] = value }
      }
      return WeatherHTTPResponse(
        status: response.statusCode, headers: headers, url: response.url, body: data)
    }
  }
#endif
