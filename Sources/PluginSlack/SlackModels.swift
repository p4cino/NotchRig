import Foundation

/// The account a token belongs to, from `auth.test`.
struct SlackIdentity: Hashable, Sendable {
  let userID: String
  let userName: String
  let teamName: String
}

/// One mention or direct message, reduced to what the list shows. The full text of a message is
/// never kept: `preview` is already sanitized and cut. Nothing here is written to disk.
struct SlackMention: Hashable, Identifiable, Sendable {
  enum Kind: Hashable, Sendable {
    case channel
    case directMessage
    case groupMessage
  }

  /// Channel and timestamp, which Slack guarantees to be unique.
  let id: String
  let kind: Kind
  /// A channel name for `.channel`, empty otherwise.
  let channelName: String
  let authorID: String
  /// The author's handle from the search result, when Slack sent one.
  let authorHandle: String
  let preview: String
  /// Seconds since 1970, from Slack's message timestamp.
  let timestamp: Double
  /// Opens in the browser when the user clicks it. Always a Slack address.
  let permalink: URL?

  var date: Date { Date(timeIntervalSince1970: timestamp) }

  /// "#general", "Direct message" or "Group message".
  var location: String {
    switch kind {
    case .channel: channelName.isEmpty ? L10n.string("Channel") : "#" + channelName
    case .directMessage: L10n.string("Direct message")
    case .groupMessage: L10n.string("Group message")
    }
  }
}

enum SlackPresence: String, Sendable, CaseIterable {
  case auto
  case away
}

/// A status the user sets: text, an emoji and, optionally, the moment it ends.
struct SlackStatus: Hashable, Sendable {
  static let maximumTextLength = 100

  let text: String
  /// `:palm_tree:` form, or empty.
  let emoji: String
  let expiresAt: Date?

  /// `nil` when the text is too long or the emoji is not a `:shortcode:`.
  init?(text: String, emoji: String, expiresAt: Date?) {
    let cleanText = SlackText.label(text, limit: Self.maximumTextLength + 1)
    guard cleanText.count <= Self.maximumTextLength,
      let cleanEmoji = Self.normalizedEmoji(emoji)
    else { return nil }
    self.text = cleanText
    self.emoji = cleanEmoji
    self.expiresAt = expiresAt
  }

  static let cleared = SlackStatus(text: "", emoji: "", expiresAt: nil)!

  var isClear: Bool { text.isEmpty && emoji.isEmpty }

  /// `":palm_tree:"` or empty; `nil` when the text cannot be a Slack emoji.
  static func normalizedEmoji(_ raw: String) -> String? {
    var name = Substring(raw.trimmingCharacters(in: .whitespacesAndNewlines))
    if name.isEmpty { return "" }
    if name.hasPrefix(":") { name = name.dropFirst() }
    if name.hasSuffix(":") { name = name.dropLast() }
    let isShortcode = name.utf8.allSatisfy {
      switch $0 {
      case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x5F, 0x2B, 0x2D: true
      default: false
      }
    }
    guard !name.isEmpty, name.utf8.count <= 100, isShortcode else { return nil }
    return ":\(name):"
  }
}

/// A status the user saved for one press, such as "In a meeting".
struct SlackStatusPreset: Codable, Hashable, Identifiable, Sendable {
  static let maximumNameLength = 30
  static let durationRange = 1...1_440

  var id: UUID
  var name: String
  var text: String
  var emoji: String
  /// Minutes until Slack clears the status by itself; `nil` keeps it until the user clears it.
  var durationMinutes: Int?

  init(
    id: UUID = UUID(), name: String, text: String, emoji: String, durationMinutes: Int? = nil
  ) {
    self.id = id
    self.name = Self.cleanName(name)
    self.text = SlackText.label(text, limit: SlackStatus.maximumTextLength)
    self.emoji = SlackStatus.normalizedEmoji(emoji) ?? ""
    self.durationMinutes = durationMinutes.map {
      min(max($0, Self.durationRange.lowerBound), Self.durationRange.upperBound)
    }
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      id: try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID(),
      name: try container.decodeIfPresent(String.self, forKey: .name) ?? "",
      text: try container.decodeIfPresent(String.self, forKey: .text) ?? "",
      emoji: try container.decodeIfPresent(String.self, forKey: .emoji) ?? "",
      durationMinutes: try container.decodeIfPresent(Int.self, forKey: .durationMinutes))
  }

  private static func cleanName(_ raw: String) -> String {
    SlackText.label(raw, limit: maximumNameLength)
  }

  /// The status this preset sets at `now`.
  func status(now: Date) -> SlackStatus? {
    // The settings field writes the number as typed, so the range is enforced here too.
    let minutes = durationMinutes.map {
      min(max($0, Self.durationRange.lowerBound), Self.durationRange.upperBound)
    }
    return SlackStatus(
      text: text, emoji: emoji,
      expiresAt: minutes.map { now.addingTimeInterval(TimeInterval($0) * 60) })
  }

  static let defaults = [
    SlackStatusPreset(
      name: "In a meeting", text: "In a meeting", emoji: ":spiral_calendar_pin:",
      durationMinutes: 60),
    SlackStatusPreset(name: "Focus", text: "Focusing", emoji: ":headphones:", durationMinutes: 120),
    SlackStatusPreset(
      name: "In a call", text: "In a call", emoji: ":telephone_receiver:", durationMinutes: 120),
    SlackStatusPreset(name: "Lunch", text: "Lunch", emoji: ":hamburger:", durationMinutes: 45),
  ]
}

/// The plugin's settings. Holds no secret: the token is only in the Keychain, and `hasToken` just
/// says there is one, so that starting the plugin never needs to read the Keychain.
struct SlackConfiguration: Codable, Equatable, Sendable {
  static let maximumPresets = 12

  var hasToken = false
  /// Off by default: polling in the background and the notch alert are opt-in.
  var mentionAlertsEnabled = false
  /// Off by default: sets a status by itself while the Meeting Status plugin sees a call.
  var callStatusEnabled = false
  /// The preset used during a call. It is also the safety net: its duration ends the status even
  /// if Notch Hub quits before the call ends.
  var callPresetID: UUID?
  var presets = SlackStatusPreset.defaults {
    didSet { if presets.count > Self.maximumPresets { presets = Array(oldValue) } }
  }

  init() {}

  /// A call needs a preset that exists: one that was removed is forgotten, and switching the call
  /// status on picks the first preset.
  func withValidCallPreset() -> SlackConfiguration {
    var copy = self
    if let id = copy.callPresetID, !copy.presets.contains(where: { $0.id == id }) {
      copy.callPresetID = nil
    }
    if copy.callStatusEnabled, copy.callPresetID == nil, let first = copy.presets.first {
      copy.callPresetID = first.id
    }
    return copy
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    hasToken = try container.decodeIfPresent(Bool.self, forKey: .hasToken) ?? false
    mentionAlertsEnabled =
      try container.decodeIfPresent(Bool.self, forKey: .mentionAlertsEnabled) ?? false
    callStatusEnabled =
      try container.decodeIfPresent(Bool.self, forKey: .callStatusEnabled) ?? false
    callPresetID = try container.decodeIfPresent(UUID.self, forKey: .callPresetID)
    let stored = try container.decodeIfPresent([SlackStatusPreset].self, forKey: .presets)
    presets = stored.map { Array($0.prefix(Self.maximumPresets)) } ?? SlackStatusPreset.defaults
  }
}

/// The moment up to which the user has seen mentions. A timestamp only, no message content.
struct SlackSeenState: Codable, Equatable, Sendable {
  var timestamp: Double?
}

/// A pasted Slack token, checked before it is stored.
enum SlackToken {
  /// `nil` when `token` may be stored; otherwise what to tell the user. The text never repeats
  /// any part of the token.
  static func problem(with token: String) -> String? {
    guard !token.isEmpty else { return L10n.string("Paste a Slack user token first.") }
    // Header values may not contain spaces or control characters. This also rejects a pasted
    // `Authorization: Bearer …` line.
    guard token.utf8.count <= 300, token.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) else {
      return L10n.string("That does not look like a Slack token.")
    }
    if token.hasPrefix("xoxb-") {
      return L10n.string(
        "That is a bot token. Notch Hub needs a user token (it starts with xoxp-).")
    }
    if token.hasPrefix("xapp-") {
      return L10n.string(
        "That is an app-level token. Notch Hub needs a user token (it starts with xoxp-).")
    }
    guard token.hasPrefix("xoxp-"), token.utf8.count >= 20 else {
      return L10n.string("That is not a Slack user token. It starts with xoxp-.")
    }
    return nil
  }
}
