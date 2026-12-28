import Foundation
import NotchPluginSDK

/// Priority tiers accepted from local scripts.
///
/// Scripts may never publish ``LiveActivityPriority/critical``, so Focus filters cannot be
/// bypassed via the Unix socket API.
public enum LocalActivityPriority: String, Codable, CaseIterable, Sendable {
  case ambient
  case standard
  case timeSensitive

  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    let raw = try container.decode(String.self)
    guard let priority = Self.clamped(from: raw) else {
      throw DecodingError.dataCorruptedError(
        in: container,
        debugDescription:
          "Invalid priority '\(raw)'. Expected ambient, standard, or timeSensitive."
      )
    }
    self = priority
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(rawValue)
  }

  /// Parses a protocol priority string, clamping `"critical"` to ``timeSensitive``.
  public static func clamped(from raw: String) -> Self? {
    switch raw {
    case "ambient": .ambient
    case "standard": .standard
    case "timeSensitive": .timeSensitive
    case "critical": .timeSensitive
    default: nil
    }
  }

  /// Clamps any SDK priority so the result never exceeds ``LiveActivityPriority/timeSensitive``.
  public static func clamped(_ priority: LiveActivityPriority) -> Self {
    switch priority {
    case .ambient: .ambient
    case .standard: .standard
    case .timeSensitive, .critical: .timeSensitive
    }
  }

  /// Converts to the SDK priority, guaranteed `<= .timeSensitive`.
  public var liveActivityPriority: LiveActivityPriority {
    switch self {
    case .ambient: .ambient
    case .standard: .standard
    case .timeSensitive: .timeSensitive
    }
  }
}

/// Content kinds supported by the local Unix socket API.
public enum LocalActivityKind: String, Codable, CaseIterable, Sendable {
  case text
  case progress
  case countdown
  case elapsed
}

/// Payload for a `publish` NDJSON request.
public struct LocalPublishRequest: Codable, Equatable, Sendable {
  public let key: String
  public let title: String
  public let systemImage: String?
  public let kind: LocalActivityKind
  public let text: String?
  public let value: Double?
  public let seconds: Double?
  public let priority: LocalActivityPriority?
  public let ttlSeconds: Int?

  public init(
    key: String,
    title: String,
    systemImage: String? = nil,
    kind: LocalActivityKind,
    text: String? = nil,
    value: Double? = nil,
    seconds: Double? = nil,
    priority: LocalActivityPriority? = nil,
    ttlSeconds: Int? = nil
  ) {
    self.key = key
    self.title = title
    self.systemImage = systemImage
    self.kind = kind
    self.text = text
    self.value = value
    self.seconds = seconds
    self.priority = priority
    self.ttlSeconds = ttlSeconds
  }

  /// Validated and sanitized form safe for display and scheduling.
  public func validated() throws -> LocalPublishRequest {
    guard LocalAPIProtocol.isValidIdentifier(key) else {
      throw LocalAPIValidationError.invalidKey(key)
    }

    let resolvedSymbol = systemImage ?? LocalAPIProtocol.defaultSystemImage
    guard LocalAPIProtocol.isValidSystemImage(resolvedSymbol) else {
      throw LocalAPIValidationError.invalidSystemImage(resolvedSymbol)
    }

    let cleanTitle = LocalAPIProtocol.sanitizeDisplayText(
      title,
      maxLength: LocalAPIProtocol.maxTitleLength
    )
    guard !cleanTitle.isEmpty else {
      throw LocalAPIValidationError.emptyTitle
    }

    if let ttlSeconds, !LocalAPIProtocol.ttlRange.contains(ttlSeconds) {
      throw LocalAPIValidationError.invalidTTL(ttlSeconds)
    }

    let cleanText: String?
    let cleanValue: Double?
    let cleanSeconds: Double?

    switch kind {
    case .text:
      guard let rawText = text else {
        throw LocalAPIValidationError.missingField("text")
      }
      let sanitized = LocalAPIProtocol.sanitizeDisplayText(
        rawText,
        maxLength: LocalAPIProtocol.maxTextLength
      )
      guard !sanitized.isEmpty else {
        throw LocalAPIValidationError.emptyText
      }
      cleanText = sanitized
      cleanValue = nil
      cleanSeconds = nil

    case .progress:
      guard let rawValue = value else {
        throw LocalAPIValidationError.missingField("value")
      }
      guard rawValue.isFinite, LocalAPIProtocol.progressRange.contains(rawValue) else {
        throw LocalAPIValidationError.invalidProgress(rawValue)
      }
      cleanText = nil
      cleanValue = rawValue
      cleanSeconds = nil

    case .countdown:
      guard let rawSeconds = seconds else {
        throw LocalAPIValidationError.missingField("seconds")
      }
      guard
        rawSeconds.isFinite,
        rawSeconds > 0,
        rawSeconds <= LocalAPIProtocol.maxCountdownSeconds
      else {
        throw LocalAPIValidationError.invalidDuration(rawSeconds)
      }
      cleanText = nil
      cleanValue = nil
      cleanSeconds = rawSeconds

    case .elapsed:
      if let rawSeconds = seconds {
        guard
          rawSeconds.isFinite,
          rawSeconds >= 0,
          rawSeconds <= LocalAPIProtocol.maxElapsedSeconds
        else {
          throw LocalAPIValidationError.invalidDuration(rawSeconds)
        }
        cleanSeconds = rawSeconds
      } else {
        cleanSeconds = nil
      }
      cleanText = nil
      cleanValue = nil
    }

    let clampedPriority = LocalActivityPriority.clamped(
      (priority ?? .standard).liveActivityPriority
    )

    return LocalPublishRequest(
      key: key,
      title: cleanTitle,
      systemImage: resolvedSymbol,
      kind: kind,
      text: cleanText,
      value: cleanValue,
      seconds: cleanSeconds,
      priority: clampedPriority,
      ttlSeconds: ttlSeconds
    )
  }
}

/// NDJSON request sent from `notchctl` or local scripts to the plugin's Unix socket server.
public enum LocalAPIRequest: Equatable, Sendable {
  case publish(LocalPublishRequest)
  case end(key: String)
  case clear
  case list
  case ping

  /// Validates identifiers, symbols, numeric ranges, and sanitizes display text.
  public func validated() throws -> LocalAPIRequest {
    switch self {
    case .publish(let payload):
      return .publish(try payload.validated())
    case .end(let key):
      guard LocalAPIProtocol.isValidIdentifier(key) else {
        throw LocalAPIValidationError.invalidKey(key)
      }
      return .end(key: key)
    case .clear, .list, .ping:
      return self
    }
  }

  /// Encodes this request as a single NDJSON line ending with `\n`.
  public func encodeLine() throws -> Data {
    let validatedRequest = try validated()
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    var data = try encoder.encode(validatedRequest)
    guard data.count <= LocalAPIProtocol.maxLineBytes else {
      throw LocalAPIValidationError.lineTooLarge(byteCount: data.count)
    }
    data.append(0x0A)
    return data
  }

  /// Decodes and validates a single NDJSON request line (with or without a trailing `\n`).
  public static func decodeLine(_ raw: Data) throws -> LocalAPIRequest {
    let line = try LocalAPIProtocol.stripFrameTerminator(raw)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let request = try decoder.decode(LocalAPIRequest.self, from: line)
    return try request.validated()
  }
}

extension LocalAPIRequest: Codable {
  private enum CodingKeys: String, CodingKey {
    case command
    case key
    case title
    case systemImage
    case kind
    case text
    case value
    case seconds
    case priority
    case ttlSeconds
  }

  private enum CommandName: String, Codable {
    case publish
    case end
    case clear
    case list
    case ping
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let command = try container.decode(CommandName.self, forKey: .command)
    switch command {
    case .publish:
      let payload = LocalPublishRequest(
        key: try container.decode(String.self, forKey: .key),
        title: try container.decode(String.self, forKey: .title),
        systemImage: try container.decodeIfPresent(String.self, forKey: .systemImage),
        kind: try container.decode(LocalActivityKind.self, forKey: .kind),
        text: try container.decodeIfPresent(String.self, forKey: .text),
        value: try container.decodeIfPresent(Double.self, forKey: .value),
        seconds: try container.decodeIfPresent(Double.self, forKey: .seconds),
        priority: try container.decodeIfPresent(LocalActivityPriority.self, forKey: .priority),
        ttlSeconds: try container.decodeIfPresent(Int.self, forKey: .ttlSeconds)
      )
      self = .publish(payload)
    case .end:
      self = .end(key: try container.decode(String.self, forKey: .key))
    case .clear:
      self = .clear
    case .list:
      self = .list
    case .ping:
      self = .ping
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .publish(let payload):
      try container.encode(CommandName.publish, forKey: .command)
      try container.encode(payload.key, forKey: .key)
      try container.encode(payload.title, forKey: .title)
      try container.encodeIfPresent(payload.systemImage, forKey: .systemImage)
      try container.encode(payload.kind, forKey: .kind)
      try container.encodeIfPresent(payload.text, forKey: .text)
      try container.encodeIfPresent(payload.value, forKey: .value)
      try container.encodeIfPresent(payload.seconds, forKey: .seconds)
      try container.encodeIfPresent(payload.priority, forKey: .priority)
      try container.encodeIfPresent(payload.ttlSeconds, forKey: .ttlSeconds)
    case .end(let key):
      try container.encode(CommandName.end, forKey: .command)
      try container.encode(key, forKey: .key)
    case .clear:
      try container.encode(CommandName.clear, forKey: .command)
    case .list:
      try container.encode(CommandName.list, forKey: .command)
    case .ping:
      try container.encode(CommandName.ping, forKey: .command)
    }
  }
}

/// Snapshot of an active script Live Activity returned by `list` and displayed in the UI.
public struct LocalActivitySnapshot: Identifiable, Codable, Hashable, Sendable {
  public var id: String { key }
  public let key: String
  public let title: String
  public let systemImage: String
  public let kind: LocalActivityKind
  public let text: String?
  public let value: Double?
  public let startsAt: Date?
  public let endsAt: Date?
  public let priority: LocalActivityPriority
  public let expiresAt: Date?

  public init(
    key: String,
    title: String,
    systemImage: String,
    kind: LocalActivityKind,
    text: String? = nil,
    value: Double? = nil,
    startsAt: Date? = nil,
    endsAt: Date? = nil,
    priority: LocalActivityPriority = .standard,
    expiresAt: Date? = nil
  ) {
    self.key = key
    self.title = title
    self.systemImage = systemImage
    self.kind = kind
    self.text = text
    self.value = value
    self.startsAt = startsAt
    self.endsAt = endsAt
    self.priority = LocalActivityPriority.clamped(priority.liveActivityPriority)
    self.expiresAt = expiresAt
  }

  /// Converts this snapshot into the SDK `LiveActivity` value published to the notch.
  public func makeLiveActivity(now: Date) -> LiveActivity {
    let content: LiveActivity.Content
    switch kind {
    case .text:
      content = .text(text ?? "")
    case .progress:
      let clamped = min(max(value ?? 0, 0), 1)
      content = .progress(clamped)
    case .countdown:
      let start = startsAt ?? now
      let end = max(endsAt ?? start, start)
      content = .countdown(start...end)
    case .elapsed:
      content = .elapsed(since: startsAt ?? now)
    }

    return LiveActivity(
      key: key,
      title: title,
      systemImage: systemImage,
      content: content,
      priority: priority.liveActivityPriority
    )
  }
}

/// NDJSON response emitted by the local Unix socket server.
public struct LocalAPIResponse: Codable, Equatable, Sendable {
  public enum Status: String, Codable, Sendable {
    case ok
    case error
  }

  public let status: Status
  public let version: Int?
  public let activities: [LocalActivitySnapshot]?
  public let message: String?

  public init(
    status: Status,
    version: Int? = nil,
    activities: [LocalActivitySnapshot]? = nil,
    message: String? = nil
  ) {
    self.status = status
    self.version = version
    self.activities = activities
    self.message = message.map {
      LocalAPIProtocol.sanitizeDisplayText($0, maxLength: LocalAPIProtocol.maxErrorMessageLength)
    }
  }

  public static func ok(
    version: Int? = nil,
    activities: [LocalActivitySnapshot]? = nil
  ) -> Self {
    Self(status: .ok, version: version, activities: activities)
  }

  public static func error(_ message: String) -> Self {
    Self(status: .error, message: message)
  }

  /// Encodes this response as a single NDJSON line ending with `\n`.
  public func encodeLine() throws -> Data {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    var data = try encoder.encode(self)
    guard data.count <= LocalAPIProtocol.maxLineBytes else {
      throw LocalAPIValidationError.lineTooLarge(byteCount: data.count)
    }
    data.append(0x0A)
    return data
  }

  /// Decodes a single NDJSON response line (with or without a trailing `\n`).
  public static func decodeLine(_ raw: Data) throws -> LocalAPIResponse {
    let line = try LocalAPIProtocol.stripFrameTerminator(raw)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(LocalAPIResponse.self, from: line)
  }
}

/// Validation errors returned when an NDJSON frame or field violates protocol rules.
public enum LocalAPIValidationError: Error, Equatable, LocalizedError, Sendable {
  case emptyLine
  case embeddedNewline
  case lineTooLarge(byteCount: Int)
  case invalidKey(String)
  case invalidSystemImage(String)
  case emptyTitle
  case emptyText
  case missingField(String)
  case invalidProgress(Double)
  case invalidDuration(Double)
  case invalidTTL(Int)

  public var errorDescription: String? {
    switch self {
    case .emptyLine:
      "Request line must not be empty."
    case .embeddedNewline:
      "Request frame must be a single line without embedded newlines."
    case .lineTooLarge(let byteCount):
      "Frame size \(byteCount) bytes exceeds maximum of \(LocalAPIProtocol.maxLineBytes) bytes."
    case .invalidKey:
      "Invalid key. Use 1-\(LocalAPIProtocol.maxIdentifierLength) ASCII characters starting with a letter or digit ([A-Za-z0-9][A-Za-z0-9._-]*)."
    case .invalidSystemImage:
      "Invalid SF Symbol name. Use 1-\(LocalAPIProtocol.maxSymbolLength) ASCII characters matching [A-Za-z0-9._-]."
    case .emptyTitle:
      "Title must not be empty."
    case .emptyText:
      "Text content must not be empty."
    case .missingField(let field):
      "Missing required field '\(field)'."
    case .invalidProgress:
      "Progress value must be a finite number between 0 and 1."
    case .invalidDuration:
      "Duration seconds must be a finite positive number within allowed bounds."
    case .invalidTTL:
      "ttlSeconds must be an integer between \(LocalAPIProtocol.ttlRange.lowerBound) and \(LocalAPIProtocol.ttlRange.upperBound)."
    }
  }
}

/// Protocol constants, framing checks, identifier/symbol validation, and text sanitization.
public enum LocalAPIProtocol {
  public static let protocolVersion = 1
  public static let maxLineBytes = 65_536
  public static let maxActiveActivities = 16
  public static let maxIdentifierLength = 64
  public static let maxSymbolLength = 64
  public static let maxTitleLength = 80
  public static let maxTextLength = 120
  public static let maxErrorMessageLength = 240
  public static let progressRange: ClosedRange<Double> = 0...1
  public static let maxCountdownSeconds: Double = 86_400
  public static let maxElapsedSeconds: Double = 604_800
  public static let ttlRange: ClosedRange<Int> = 1...86_400
  public static let defaultSystemImage = "terminal"

  /// Validates an activity identifier (`1...64`, `[A-Za-z0-9][A-Za-z0-9._-]*`).
  public static func isValidIdentifier(_ value: String) -> Bool {
    isValidASCIIAllowlist(value, maxLength: maxIdentifierLength)
  }

  /// Validates an SF Symbol name (`1...64`, `[A-Za-z0-9][A-Za-z0-9._-]*`, no `".."`).
  public static func isValidSystemImage(_ value: String) -> Bool {
    isValidASCIIAllowlist(value, maxLength: maxSymbolLength) && !value.contains("..")
  }

  private static func isValidASCIIAllowlist(_ value: String, maxLength: Int) -> Bool {
    let bytes = value.utf8
    guard !bytes.isEmpty, bytes.count <= maxLength else { return false }
    guard let first = bytes.first, isASCIIAlphanumeric(first) else { return false }
    for byte in bytes.dropFirst() {
      let allowed =
        isASCIIAlphanumeric(byte)
        || byte == 0x2E  // '.'
        || byte == 0x5F  // '_'
        || byte == 0x2D  // '-'
      if !allowed { return false }
    }
    return true
  }

  private static func isASCIIAlphanumeric(_ byte: UInt8) -> Bool {
    (0x30...0x39).contains(byte)
      || (0x41...0x5A).contains(byte)
      || (0x61...0x7A).contains(byte)
  }

  /// Strips Unicode `Cc`/`Cf`/bidi controls (preserving ZWJ `U+200D`), collapses separators and
  /// whitespace to single ASCII spaces, trims ends, and caps scalar & character length.
  public static func sanitizeDisplayText(_ raw: String, maxLength: Int) -> String {
    guard maxLength > 0 else { return "" }
    var result = ""
    result.reserveCapacity(min(raw.count, maxLength))
    var lastWasWhitespace = true
    var emittedScalars = 0

    for scalar in raw.unicodeScalars {
      if isCollapsibleWhitespace(scalar) {
        if !lastWasWhitespace {
          if emittedScalars >= maxLength {
            break
          }
          result.append(" ")
          emittedScalars += 1
          lastWasWhitespace = true
        }
      } else if isControlOrFormat(scalar, allowZWJ: true) {
        continue
      } else {
        if emittedScalars >= maxLength {
          break
        }
        result.unicodeScalars.append(scalar)
        emittedScalars += 1
        lastWasWhitespace = false
      }
    }

    let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count > maxLength else { return trimmed }
    return String(trimmed.prefix(maxLength)).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func isControlOrFormat(
    _ scalar: Unicode.Scalar,
    allowZWJ: Bool
  ) -> Bool {
    if allowZWJ && scalar.value == 0x200D {
      return false
    }
    if isBidiControl(scalar) {
      return true
    }
    let category = scalar.properties.generalCategory
    return category == .control || category == .format
  }

  private static func isBidiControl(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x061C, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069:
      true
    default:
      false
    }
  }

  private static func isCollapsibleWhitespace(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x0009, 0x000A, 0x000B, 0x000C, 0x000D, 0x0020, 0x0085:
      return true
    default:
      let category = scalar.properties.generalCategory
      return category == .spaceSeparator
        || category == .lineSeparator
        || category == .paragraphSeparator
    }
  }

  static func stripFrameTerminator(_ raw: Data) throws -> Data {
    var line = raw
    if line.last == 0x0A {
      line = line.dropLast()
      if line.last == 0x0D {
        line = line.dropLast()
      }
    }
    guard line.count <= maxLineBytes else {
      throw LocalAPIValidationError.lineTooLarge(byteCount: line.count)
    }
    guard !line.isEmpty else {
      throw LocalAPIValidationError.emptyLine
    }
    if line.contains(0x0A) || line.contains(0x0D) {
      throw LocalAPIValidationError.embeddedNewline
    }
    return line
  }
}
