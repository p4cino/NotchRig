import Foundation
import NotchHTTP

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Sends HTTP requests. Replaceable in tests.
protocol HTTPClient: Sendable {
  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// Keeps no cookies, cache or credentials. Each request has its own session, so an idle plugin
/// holds no connection. Redirects are refused: following one could send the token to another host.
struct URLSessionHTTPClient: HTTPClient {
  /// Jira asks for `fields=*all`, so one large or hostile response would otherwise be materialized
  /// whole. Every other network path in the repo is capped the same way.
  static let maximumResponseBytes = 2 * 1024 * 1024

  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let policy = NotchHTTPPolicy(
      redirectPolicy: .refuse,
      maxResponseBytes: Self.maximumResponseBytes,
      requestTimeout: 30,
      resourceTimeout: 60
    )
    do {
      return try await NotchHTTPClient.send(request, policy: policy)
    } catch NotchHTTPError.responseTooLarge {
      throw URLError(.dataLengthExceedsMaximum)
    } catch NotchHTTPError.invalidResponse {
      throw URLError(.badServerResponse)
    }
  }
}
