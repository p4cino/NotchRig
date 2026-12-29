#if os(macOS)
  import Foundation
  import NotchHTTP

  /// Keeps no cookies, cache or credentials. Each request has its own session, so an idle plugin
  /// holds no connection. Redirects are refused: following one could send a token to another host.
  struct URLSessionSpotifyHTTPClient: SpotifyHTTPClient {
    func send(_ request: URLRequest, maxBytes: Int) async throws -> (Data, HTTPURLResponse) {
      let policy = NotchHTTPPolicy(
        redirectPolicy: .refuse,
        maxResponseBytes: maxBytes,
        requestTimeout: 20,
        resourceTimeout: 40
      )
      do {
        return try await NotchHTTPClient.send(request, policy: policy)
      } catch NotchHTTPError.responseTooLarge {
        throw SpotifyError.responseTooLarge
      } catch NotchHTTPError.invalidResponse {
        throw URLError(.badServerResponse)
      }
    }
  }
#endif
