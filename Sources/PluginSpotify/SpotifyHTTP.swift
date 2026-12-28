import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Sends HTTP requests. Replaceable in tests.
///
/// An implementation must not follow redirects, keep cookies or caches, and must stop reading
/// after `maxBytes`.
protocol SpotifyHTTPClient: Sendable {
  func send(_ request: URLRequest, maxBytes: Int) async throws -> (Data, HTTPURLResponse)
}

/// The only places Notch Hub talks to.
enum SpotifyEndpoint {
  static let accountsHost = "accounts.spotify.com"
  static let apiHost = "api.spotify.com"
  static let authorize = "https://accounts.spotify.com/authorize"
  static let token = "https://accounts.spotify.com/api/token"
  static let queue = "https://api.spotify.com/v1/me/player/queue"

  /// HTTPS, one of the two Spotify hosts, no credentials in the URL, the default port.
  static func isPinned(_ url: URL) -> Bool {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      components.scheme == "https",
      let host = components.host?.lowercased(), host == accountsHost || host == apiHost,
      components.user == nil, components.password == nil, components.port == nil
    else { return false }
    return true
  }
}

/// Builds the requests and sends them through the pinned, redirect-free client.
struct SpotifyTransport: Sendable {
  /// Token and queue answers are small. Anything larger is not what Spotify documents.
  static let maximumResponseBytes = 262_144

  let client: any SpotifyHTTPClient

  /// Returns the answer whatever its status, so each caller can give it its own meaning.
  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    guard let url = request.url, SpotifyEndpoint.isPinned(url) else {
      throw SpotifyError.blockedRequest
    }
    let result: (Data, HTTPURLResponse)
    do {
      result = try await client.send(request, maxBytes: Self.maximumResponseBytes)
    } catch is CancellationError {
      throw CancellationError()
    } catch let error as URLError where error.code == .cancelled {
      throw CancellationError()
    } catch let error as SpotifyError {
      throw error
    } catch {
      // The underlying error may echo the URL or the request, so its text is dropped on purpose.
      throw SpotifyError.network
    }
    try Task.checkCancellation()
    guard result.0.count <= Self.maximumResponseBytes else { throw SpotifyError.responseTooLarge }
    if let finalURL = result.1.url, !SpotifyEndpoint.isPinned(finalURL) {
      throw SpotifyError.blockedRequest
    }
    return result
  }

  // MARK: Requests

  /// A form POST to the token endpoint. PKCE needs no client secret and no `Authorization`.
  static func tokenRequest(fields: [String: String]) -> URLRequest? {
    guard let url = URL(string: SpotifyEndpoint.token) else { return nil }
    var request = baseRequest(url)
    request.httpMethod = "POST"
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    request.httpBody = Data(formEncoded(fields).utf8)
    return request
  }

  static func queueRequest(accessToken: String) -> URLRequest? {
    guard let url = URL(string: SpotifyEndpoint.queue) else { return nil }
    var request = baseRequest(url)
    request.httpMethod = "GET"
    request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
    return request
  }

  private static func baseRequest(_ url: URL) -> URLRequest {
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
    request.timeoutInterval = 20
    request.httpShouldHandleCookies = false
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    // No compression: the byte cap then counts what was actually sent.
    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    request.setValue("NotchHub", forHTTPHeaderField: "User-Agent")
    return request
  }

  /// `application/x-www-form-urlencoded` with only unreserved characters left as they are.
  static func formEncoded(_ fields: [String: String]) -> String {
    fields.sorted { $0.key < $1.key }
      .map { "\(percentEncoded($0.key))=\(percentEncoded($0.value))" }
      .joined(separator: "&")
  }

  private static let unreserved = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

  private static func percentEncoded(_ text: String) -> String {
    text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
  }

  /// Seconds from a `Retry-After` header, if it holds a plain number.
  static func retryAfter(_ response: HTTPURLResponse) -> TimeInterval? {
    guard
      let value = response.value(forHTTPHeaderField: "Retry-After")?
        .trimmingCharacters(in: .whitespaces),
      let seconds = Int(value), seconds >= 0
    else { return nil }
    return TimeInterval(min(seconds, 86_400))
  }
}
