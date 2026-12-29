import Foundation

/// Everything that turns text from Slack into text the notch may show. Slack messages are written
/// by other people, so none of it is trusted: control characters, invisible formatting characters
/// (which include every bidirectional override) and Slack's own markup are removed, and the result
/// is shown as plain text, never rendered as Markdown or HTML.
enum SlackText {
  /// Characters of a message shown in the list.
  static let previewLimit = 120
  /// How much of a message is looked at, in Unicode scalars. Anything past it can never be shown.
  private static let inputLimit = 2_000
  /// A shown character may stack many combining marks. On average four scalars per character are
  /// shown, and no single character may have more than `maximumClusterScalars` (the longest
  /// emoji sequences have ten).
  private static let scalarsPerCharacter = 4
  private static let maximumClusterScalars = 12

  /// Removes control characters (Unicode `Cc`) and format characters (`Cf`, including bidi marks).
  /// Line breaks and tabs become spaces, so that a message cannot add lines of its own.
  /// `allowJoiner` keeps U+200D only inside an emoji sequence, so emoji survive; identifiers
  /// never need it. At most `maxScalars` scalars of `raw` are read.
  static func stripped(
    _ raw: some StringProtocol, allowJoiner: Bool = false, maxScalars: Int = inputLimit
  ) -> String {
    let input = Array(raw.unicodeScalars.prefix(maxScalars))
    var scalars = String.UnicodeScalarView()
    for (index, scalar) in input.enumerated() {
      switch scalar.properties.generalCategory {
      case .control:
        if scalar == "\n" || scalar == "\t" || scalar == "\r" { scalars.append(" ") }
      case .format:
        if allowJoiner, scalar == "\u{200D}", isInsideEmoji(input, at: index) {
          scalars.append(scalar)
        }
      case .lineSeparator, .paragraphSeparator:
        scalars.append(" ")
      default:
        scalars.append(scalar)
      }
    }
    return String(scalars)
  }

  /// A joiner between two emoji (optionally after a variation selector) glues them together.
  private static func isInsideEmoji(_ scalars: [Unicode.Scalar], at index: Int) -> Bool {
    func isEmoji(_ scalar: Unicode.Scalar) -> Bool {
      scalar.value > 0x7F && scalar.properties.isEmoji
    }
    guard index > 0, index + 1 < scalars.count, isEmoji(scalars[index + 1]) else { return false }
    let previous = scalars[index - 1]
    return isEmoji(previous) || previous.properties.isVariationSelector
  }

  /// One short line of text that is not a message: a channel, a name, a team.
  static func label(_ raw: String, limit: Int = 60) -> String {
    let clean = stripped(raw, maxScalars: limit * scalarsPerCharacter)
    return truncated(collapsed(clean), to: limit)
  }

  /// The first `limit` characters of a message as plain text on one line.
  static func preview(_ raw: String, limit: Int = previewLimit) -> String {
    let clean = stripped(raw, allowJoiner: true)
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

  /// At most `limit` characters, four scalars per character on average and twelve for any one,
  /// so that a character built from combining marks cannot get through. A cut is marked with "…".
  static func truncated(_ text: String, to limit: Int) -> String {
    var kept = text.startIndex
    var characters = 0
    var scalars = 0
    while kept < text.endIndex {
      let next = text.index(after: kept)
      let cost = text.unicodeScalars.distance(from: kept, to: next)
      if characters == limit || cost > maximumClusterScalars
        || scalars + cost > limit * scalarsPerCharacter
      {
        break
      }
      characters += 1
      scalars += cost
      kept = next
    }
    guard kept < text.endIndex else { return text }
    return text[..<kept].trimmingCharacters(in: .whitespaces) + "…"
  }

  // MARK: Time

  /// "now", "5 min", "3 h", "2 d", "3 w". Short, because the list is narrow.
  static func relativeTime(from date: Date, now: Date) -> String {
    let seconds = now.timeIntervalSince(date)
    switch seconds {
    case ..<60: return L10n.string("now")
    case ..<3_600: return L10n.format("%lld min", Int(seconds / 60))
    case ..<86_400: return L10n.format("%lld h", Int(seconds / 3_600))
    case ..<604_800: return L10n.format("%lld d", Int(seconds / 86_400))
    default: return L10n.format("%lld w", Int(seconds / 604_800))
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
      // Plain ASCII, exactly as written: percent-encoding in the host is how a look-alike host
      // would slip past the suffix check.
      components.percentEncodedHost?.lowercased() == host,
      host.utf8.allSatisfy({
        ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2E || $0 == 0x2D
      }),
      host == "slack.com" || host.hasSuffix(".slack.com"),
      components.user == nil, components.password == nil, components.port == nil
    else { return nil }
    return components.url
  }
}
