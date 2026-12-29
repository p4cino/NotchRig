import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Sends HTTP requests. Replaceable in tests.
protocol HTTPClient: Sendable {
  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// Keeps no cookies, cache or credentials. Each request has its own session, so an idle plugin
/// holds no connection.
struct URLSessionHTTPClient: HTTPClient {
  /// Jira asks for `fields=*all`, so one large or hostile response would otherwise be materialized
  /// whole. Every other network path in the repo is capped the same way.
  static let maximumResponseBytes = 2 * 1024 * 1024

  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 30
    configuration.timeoutIntervalForResource = 60
    configuration.httpCookieStorage = nil
    configuration.urlCache = nil
    configuration.urlCredentialStorage = nil
    let session = URLSession(
      configuration: configuration, delegate: RedirectRefuser(), delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }

    let (data, response) = try await session.data(for: request)
    guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    guard data.count <= Self.maximumResponseBytes else {
      throw URLError(.dataLengthExceedsMaximum)
    }
    return (data, response)
  }
}

/// The API never redirects. Following one could send the token to another host.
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
