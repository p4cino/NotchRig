#if os(macOS)
  import Foundation
  import NotchHTTP

  /// Keeps no cookies, cache or credentials. Each request has its own session, so an idle plugin
  /// holds no connection. Redirects are refused: following one could send a key to another host.
  struct URLSessionQuotaHTTPClient: QuotaHTTPClient {
    func send(_ request: URLRequest, maxBytes: Int) async throws -> (Data, HTTPURLResponse) {
      let policy = NotchHTTPPolicy(
        redirectPolicy: .refuse,
        maxResponseBytes: maxBytes,
        requestTimeout: 30,
        resourceTimeout: 60
      )
      do {
        return try await NotchHTTPClient.send(request, policy: policy)
      } catch NotchHTTPError.responseTooLarge {
        throw QuotaError.responseTooLarge
      } catch NotchHTTPError.invalidResponse {
        throw URLError(.badServerResponse)
      }
    }
  }
#endif
