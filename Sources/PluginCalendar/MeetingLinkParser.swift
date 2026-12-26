import Foundation

/// Finds the link that joins an online meeting in the free-form fields of a calendar event.
enum MeetingLinkParser {
  private static let delimiters = Set<Character>("<>\"'()[]{}|\\`,;")
  private static let trailingPunctuation = Set<Character>(".:!?*")
  private static let blockedPrefixSchemes: Set<String> = [
    "javascript:", "data:", "file:", "vbscript:", "blob:", "mailto:",
  ]
  /// Google Calendar and Outlook store notes as HTML. "&amp;" comes last so nothing is decoded twice.
  private static let entities = [
    ("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""),
    ("&apos;", "'"), ("&#39;", "'"), ("&#x27;", "'"), ("&amp;", "&"),
  ]

  /// Searches the most deliberate field first. Within a text, the first meeting link wins.
  static func link(url: URL? = nil, location: String? = nil, notes: String? = nil) -> MeetingLink? {
    url.flatMap { meetingLink($0.absoluteString) }
      ?? location.flatMap(firstLink)
      ?? notes.flatMap(firstLink)
  }

  private static func firstLink(in text: String) -> MeetingLink? {
    entities
      .reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1, options: .caseInsensitive) }
      .split { $0.isWhitespace || delimiters.contains($0) }
      .lazy
      .compactMap(address)
      .compactMap { meetingLink($0) }
      .first
  }

  /// Extracts a web address from a word such as `Link:https://zoom.us/j/1.` or `zoom.us/j/1`.
  private static func address(in word: Substring) -> String? {
    var word = word
    while let last = word.last, trailingPunctuation.contains(last) {
      word.removeLast()
    }
    if let separator = word.range(of: "://") {
      let before = word[..<separator.lowerBound]
      let schemeStart =
        before.lastIndex { !($0.isASCII && ($0.isLetter || $0.isNumber || "+.-".contains($0))) }
        .map { before.index(after: $0) } ?? before.startIndex
      let scheme = before[schemeStart...].lowercased()
      guard scheme == "https" || scheme == "http" else { return nil }
      let prefix = before[..<schemeStart]
      guard
        !prefix.contains(where: { "/?#@".contains($0) }),
        !blockedPrefixSchemes.contains(prefix.lowercased())
      else { return nil }
      return String(word[schemeStart...])
    }
    guard word.contains("/") else { return nil }
    return "https://\(word)"
  }

  private static func meetingLink(_ address: String, unwrapping: Bool = true) -> MeetingLink? {
    guard let components = URLComponents(string: address) else { return nil }
    if let link = MeetingLink(components) { return link }
    guard unwrapping, let target = redirectTarget(of: components) else { return nil }
    return meetingLink(target, unwrapping: false)
  }

  /// Mail servers and Google Calendar wrap links in a redirect that hides the meeting's host.
  private static func redirectTarget(of components: URLComponents) -> String? {
    guard let host = MeetingLink.webHost(of: components) else { return nil }
    let parameters: Set<String>
    if host.hasSuffix(".safelinks.protection.outlook.com") {
      parameters = ["url"]
    } else if host == "www.google.com", components.path == "/url" {
      parameters = ["q", "url"]
    } else {
      return nil
    }
    return components.queryItems?.first { parameters.contains($0.name) }?.value
  }
}
