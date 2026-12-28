import Foundation

/// Everything that turns text from Slack into text the notch may show. Slack messages are written
/// by other people, so none of it is trusted: control characters, invisible formatting characters
/// (which include every bidirectional override) and Slack's own markup are removed, and the result
/// is shown as plain text, never rendered as Markdown or HTML.
enum SlackText {
  /// Characters of a message shown in the list.
  static let previewLimit = 120
  /// How much of a message is looked at. Anything past it can never be shown.
  private static let inputLimit = 2_000

  /// Removes control characters (Unicode `Cc`) and format characters (`Cf`, including bidi marks).
  /// Line breaks and tabs become spaces, so that a message cannot add lines of its own.
  /// `allowJoiner` keeps U+200D so emoji sequences survive; identifiers never need it.
  static func stripped(_ raw: some StringProtocol, allowJoiner: Bool = false) -> String {
    var scalars = String.UnicodeScalarView()
    for scalar in raw.unicodeScalars {
      switch scalar.properties.generalCategory {
      case .control:
        if scalar == "\n" || scalar == "\t" || scalar == "\r" { scalars.append(" ") }
      case .format:
        if allowJoiner, scalar == "\u{200D}" { scalars.append(scalar) }
      case .lineSeparator, .paragraphSeparator:
        scalars.append(" ")
      default:
        scalars.append(scalar)
      }
    }
    return String(scalars)
  }

  /// One short line of text that is not a message: a channel, a name, a team.
  static func label(_ raw: String, limit: Int = 60) -> String {
    truncated(collapsed(stripped(raw.prefix(limit * 4))), to: limit)
  }

  /// The first `limit` characters of a message as plain text on one line.
  static func preview(_ raw: String, limit: Int = previewLimit) -> String {
    let clean = stripped(raw.prefix(inputLimit), allowJoiner: true)
    return truncated(collapsed(plain(fromSlackMarkup: clean)), to: limit)
  }

  /// Slack writes mentions, channels and links as `<…>` and escapes `&`, `<` and `>`.
  /// Link labels are shown, the addresses behind them are not: nothing in the list is a link.
  static func plain(fromSlackMarkup text: String) -> String {
    let replaced = text.replacing(/<([^<>]{1,300})>/) { match in
      markup(String(match.output.1))
    }
    return
      replaced
      .replacingOccurrences(of: "&lt;", with: "<")
      .replacingOccurrences(of: "&gt;", with: ">")
      .replacingOccurrences(of: "&amp;", with: "&")
  }

  private static func markup(_ body: String) -> String {
    let parts = body.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
    let target = parts.first.map(String.init) ?? ""
    let label = parts.count > 1 ? String(parts[1]) : nil
    if target.hasPrefix("@") {
      return "@" + (label ?? "user")
    }
    if target.hasPrefix("#") {
      return "#" + (label ?? "channel")
    }
    if target.hasPrefix("!") {
      if let label { return label.hasPrefix("@") ? label : "@" + label }
      let name = target.dropFirst().prefix { $0 != "^" }
      return name.isEmpty ? "@channel" : "@" + name
    }
    return label ?? target
  }

  static func collapsed(_ text: String) -> String {
    text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  static func truncated(_ text: String, to limit: Int) -> String {
    guard let end = text.index(text.startIndex, offsetBy: limit, limitedBy: text.endIndex),
      end < text.endIndex
    else { return text }
    return text[..<end].trimmingCharacters(in: .whitespaces) + "…"
  }

  // MARK: Time

  /// "now", "5 min", "3 h", "2 d", "3 w". Short, because the list is narrow.
  static func relativeTime(from date: Date, now: Date) -> String {
    let seconds = now.timeIntervalSince(date)
    switch seconds {
    case ..<60: return "now"
    case ..<3_600: return "\(Int(seconds / 60)) min"
    case ..<86_400: return "\(Int(seconds / 3_600)) h"
    case ..<604_800: return "\(Int(seconds / 86_400)) d"
    default: return "\(Int(seconds / 604_800)) w"
    }
  }

  // MARK: Links

  /// A message's permalink, only when it points at Slack itself over HTTPS. The text is used for
  /// a link that opens when the user clicks it; anything else is dropped.
  static func permalink(_ raw: String?) -> URL? {
    guard let raw, raw.utf8.count <= 500,
      let components = URLComponents(string: raw),
      components.scheme == "https",
      let host = components.host?.lowercased(),
      host == "slack.com" || host.hasSuffix(".slack.com"),
      components.user == nil, components.password == nil, components.port == nil
    else { return nil }
    return components.url
  }
}
