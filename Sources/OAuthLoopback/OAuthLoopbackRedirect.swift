import Foundation

// Loopback redirect for OAuth sign-in with PKCE, shared by the plugins that sign in through the
// user's browser (Spotify, Cloud Upload). Plain Swift: the `Network.framework` listener lives under
// `macOS/`, behind these protocols, so that every plugin tests its flow with fakes.

/// Waits for the provider's redirect on this Mac.
///
/// The redirect goes to `http://127.0.0.1:<port>/callback`, a loopback address with a port chosen
/// by the system (RFC 8252, section 7.3), so no fixed port is ever occupied.
@MainActor
public protocol OAuthLoopbackListening: Sendable {
  /// Starts listening on `127.0.0.1`, on a free port, and nowhere else.
  func open() async throws -> any OAuthLoopbackSession
}

/// One listening socket for one sign-in attempt.
@MainActor
public protocol OAuthLoopbackSession: AnyObject {
  /// The redirect URI of this attempt, `http://127.0.0.1:<port>/callback`.
  var redirectURI: String { get }

  /// Returns the target of the first request for which `accepts` is true, after answering the
  /// browser, and closes the socket. Other requests get an error page and are ignored.
  /// Throws `CancellationError` when the surrounding task is cancelled, and the error the listener
  /// was created with when the socket fails.
  func callback(accepting accepts: @escaping @Sendable (URL) -> Bool) async throws -> URL

  /// Stops listening and drops every connection. Safe to call more than once.
  func close()
}

/// The one path on the loopback listener, and the strict reading of the request that reaches it.
public enum OAuthLoopbackRequest {
  public static let path = "/callback"
  public static let maximumHeadBytes = 8192

  public enum Reading: Equatable, Sendable {
    /// More bytes are needed.
    case incomplete
    /// Not the redirect. `status` is what the browser is told.
    case rejected(status: Int)
    /// The URL the browser asked for, on the loopback address.
    case callback(URL)
  }

  public static func redirectURI(port: UInt16) -> String {
    "http://127.0.0.1:\(port)\(path)"
  }

  /// Reads the head of an HTTP request: a `GET` of `/callback` with a query, for the loopback
  /// address and `port`. The `Host` check keeps a page on the web that points a DNS name at
  /// `127.0.0.1` from reaching the listener.
  public static func read(_ data: Data, port: UInt16) -> Reading {
    let terminator = Data("\r\n\r\n".utf8)
    guard let end = data.range(of: terminator) else {
      return data.count >= maximumHeadBytes ? .rejected(status: 431) : .incomplete
    }
    guard end.lowerBound <= maximumHeadBytes,
      let head = String(data: data[..<end.lowerBound], encoding: .ascii)
    else { return .rejected(status: 400) }
    let lines = head.components(separatedBy: "\r\n")
    let parts = lines[0].split(separator: " ", omittingEmptySubsequences: false)
    guard parts.count == 3, parts[2] == "HTTP/1.1" || parts[2] == "HTTP/1.0" else {
      return .rejected(status: 400)
    }
    guard parts[0] == "GET" else { return .rejected(status: 405) }
    let target = String(parts[1])
    guard target == path || target.hasPrefix(path + "?") else { return .rejected(status: 404) }

    let hosts = lines.dropFirst().compactMap { line -> String? in
      guard let colon = line.firstIndex(of: ":"),
        line[..<colon].lowercased() == "host"
      else { return nil }
      return line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
    }
    guard hosts.count == 1, hosts[0] == "127.0.0.1:\(port)",
      let url = URL(string: "http://127.0.0.1:\(port)\(target)")
    else { return .rejected(status: 400) }
    return .callback(url)
  }

  /// A complete response that tells the browser tab it can be closed. It carries nothing from the
  /// request, so nothing can be reflected into the page.
  public static func response(status: Int) -> Data {
    let isSuccess = status == 200
    let body =
      isSuccess
      ? "<!doctype html><meta charset=\"utf-8\"><title>Notch Hub</title>"
        + "<p>You can close this tab and go back to Notch Hub.</p>"
      : "<!doctype html><meta charset=\"utf-8\"><title>Notch Hub</title><p>Not found.</p>"
    let reason =
      switch status {
      case 200: "OK"
      case 404: "Not Found"
      case 405: "Method Not Allowed"
      case 431: "Request Header Fields Too Large"
      default: "Bad Request"
      }
    let head = [
      "HTTP/1.1 \(status) \(reason)",
      "Content-Type: text/html; charset=utf-8",
      "Content-Length: \(body.utf8.count)",
      "Cache-Control: no-store",
      "Referrer-Policy: no-referrer",
      "Content-Security-Policy: default-src 'none'",
      "X-Content-Type-Options: nosniff",
      "Connection: close",
      "",
      "",
    ].joined(separator: "\r\n")
    return Data((head + body).utf8)
  }
}
