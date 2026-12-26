import Foundation

/// A URL that is safe to store and to open: `http` or `https`, with a host and no credentials.
///
/// Everything the browser reports passes through `validate`, and so does every stored bookmark
/// when it is loaded and when it is opened, so a damaged or edited file cannot make the opener
/// launch a `file:` or `javascript:` URL.
struct BookmarkURL: Hashable, Sendable {
  enum Failure: Error, Equatable {
    case empty
    case tooLong
    /// Control, whitespace, backslash or invisible formatting characters, or not a URL at all.
    case malformed
    /// Any scheme except `http` and `https`: `javascript:`, `file:`, `data:`, `chrome:`, ...
    case unsupportedScheme
    case credentials
  }

  static let maximumLength = 8192
  private static let allowedSchemes: Set<String> = ["http", "https"]

  /// The text as the browser reported it, trimmed. This is what is stored.
  let string: String
  /// Built from the validated components, never from the raw text.
  let url: URL
  /// Two URLs with the same key are the same bookmark.
  let key: String

  /// - Throws: `Failure`.
  static func validate(_ raw: String) throws(Failure) -> BookmarkURL {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { throw .empty }
    guard text.count <= maximumLength else { throw .tooLong }
    for scalar in text.unicodeScalars where isForbidden(scalar) {
      throw .malformed
    }
    guard var components = URLComponents(string: text), let scheme = components.scheme?.lowercased()
    else {
      // Text that does not parse (`data:text/html,<b>`) is still named for what it is when it
      // starts with a scheme of its own; anything else is simply not a URL.
      throw leadingScheme(of: text).map {
        allowedSchemes.contains($0) ? .malformed : .unsupportedScheme
      } ?? .malformed
    }
    guard allowedSchemes.contains(scheme) else { throw .unsupportedScheme }
    guard let host = components.host, !host.isEmpty else { throw .malformed }
    guard components.user == nil, components.password == nil else { throw .credentials }
    if let port = components.port, !(1...65535).contains(port) { throw .malformed }
    components.scheme = scheme
    guard let url = components.url else { throw .malformed }
    return BookmarkURL(
      string: text,
      url: url,
      key: key(scheme: scheme, host: host, components: components)
    )
  }

  /// The scheme the text starts with (`name:`), lowercased, if it has one.
  private static func leadingScheme(of text: String) -> String? {
    guard let colon = text.firstIndex(of: ":") else { return nil }
    let name = text[..<colon]
    guard let first = name.first, first.isASCII, first.isLetter,
      name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) })
    else { return nil }
    return name.lowercased()
  }

  private static func key(scheme: String, host: String, components: URLComponents) -> String {
    var lowered = host.lowercased()
    if lowered.hasSuffix(".") { lowered.removeLast() }
    var key = "\(scheme)://\(lowered)"
    let defaultPort = scheme == "https" ? 443 : 80
    if let port = components.port, port != defaultPort {
      key += ":\(port)"
    }
    key += components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
    if let query = components.percentEncodedQuery {
      key += "?\(query)"
    }
    // A fragment is the route of a single-page app (`/#/inbox`, `/#!/inbox`); any other fragment
    // is only a position on the same page.
    if let fragment = components.percentEncodedFragment,
      fragment.hasPrefix("/") || fragment.hasPrefix("!")
    {
      key += "#\(fragment)"
    }
    return key
  }

  private static func isForbidden(_ scalar: Unicode.Scalar) -> Bool {
    if scalar == "\\" { return true }
    if scalar.properties.isWhitespace { return true }
    switch scalar.properties.generalCategory {
    case .control, .format, .lineSeparator, .paragraphSeparator: return true
    default: return false
    }
  }

  /// Host without `www.`, for display.
  var displayHost: String {
    let host = url.host(percentEncoded: false) ?? ""
    return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
  }
}
