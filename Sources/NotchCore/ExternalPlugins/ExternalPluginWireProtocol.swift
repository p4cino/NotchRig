import Foundation
import NotchPluginSDK

/// Messages sent from the Notch Hub host to an external plugin process over stdin (NDJSON).
public enum ExternalPluginHostMessage: Equatable, Sendable {
  case start
  case stop
  case performCommand(key: String)
}

/// Messages sent from an external plugin process to the Notch Hub host over stdout (NDJSON).
public enum ExternalPluginMessage: Equatable, Sendable {
  public enum LogLevel: String, Codable, Equatable, Sendable {
    case debug
    case info
    case warning
    case error
  }

  public struct ActivityPayload: Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let contentText: String
    public let systemImage: String
    public let priority: LiveActivityPriority

    public init(
      id: String,
      title: String,
      contentText: String,
      systemImage: String,
      priority: LiveActivityPriority = .standard
    ) {
      self.id = id
      self.title = title
      self.contentText = contentText
      self.systemImage = systemImage
      self.priority = priority
    }
  }

  public struct CommandPayload: Codable, Equatable, Sendable {
    public let key: String
    public let title: String
    public let keywords: [String]
    public let systemImage: String

    public init(
      key: String,
      title: String,
      keywords: [String] = [],
      systemImage: String
    ) {
      self.key = key
      self.title = title
      self.keywords = keywords
      self.systemImage = systemImage
    }
  }

  case ready(sdkVersion: String)
  case publishActivity(ActivityPayload)
  case clearActivity(id: String)
  case registerCommands([CommandPayload])
  case clearCommands
  case setExpandedText(title: String, body: String)
  case log(level: LogLevel, message: String)
}

/// Errors produced when encoding or decoding newline-delimited JSON protocol frames.
public enum ExternalPluginWireError: Error, Equatable, Sendable, CustomStringConvertible {
  case lineTooLong(Int)
  case emptyLine
  case invalidJSON(String)
  case unknownMessageType(String)
  case invalidPayload(String)

  public var description: String {
    switch self {
    case .lineTooLong(let count):
      "Protocol frame exceeds maximum size of \(ExternalPluginWireCodec.maxLineBytes) bytes (\(count) bytes)."
    case .emptyLine:
      "Protocol frame is empty."
    case .invalidJSON(let detail):
      "Malformed JSON frame: \(detail)"
    case .unknownMessageType(let type):
      "Unknown message type '\(type)'."
    case .invalidPayload(let detail):
      "Invalid message payload: \(detail)"
    }
  }
}

/// Encodes and decodes newline-delimited JSON frames with strict size and field validation.
public enum ExternalPluginWireCodec {
  public static let maxLineBytes = 64 * 1024
  public static let maxCommandsPerPlugin = 64
  public static let maxKeywordsPerCommand = 16
  public static let maxIdentifierLength = 128
  public static let maxTitleLength = 80
  public static let maxContentTextLength = 120
  public static let maxExpandedBodyLength = 4 * 1024
  public static let maxLogMessageLength = 1024

  public static func encodeHostMessage(
    _ message: ExternalPluginHostMessage
  ) throws(ExternalPluginWireError) -> Data {
    let envelope: HostEnvelope =
      switch message {
      case .start:
        HostEnvelope(type: "start", key: nil)
      case .stop:
        HostEnvelope(type: "stop", key: nil)
      case .performCommand(let key):
        HostEnvelope(type: "performCommand", key: key)
      }
    let encoded: Data
    do {
      encoded = try JSONEncoder().encode(envelope)
    } catch {
      throw .invalidJSON(error.localizedDescription)
    }
    var line = encoded
    line.append(0x0A)
    guard line.count <= maxLineBytes else {
      throw .lineTooLong(line.count)
    }
    return line
  }

  public static func decodeHostMessage(
    fromLine line: Data
  ) throws(ExternalPluginWireError) -> ExternalPluginHostMessage {
    let trimmed = try validateAndTrimLine(line)
    let envelope: HostEnvelope
    do {
      envelope = try JSONDecoder().decode(HostEnvelope.self, from: trimmed)
    } catch {
      throw .invalidJSON(error.localizedDescription)
    }
    switch envelope.type {
    case "start":
      return .start
    case "stop":
      return .stop
    case "performCommand":
      guard let key = envelope.key, !key.isEmpty, key.count <= maxIdentifierLength else {
        throw .invalidPayload("performCommand requires a non-empty 'key'.")
      }
      return .performCommand(key: key)
    default:
      throw .unknownMessageType(envelope.type)
    }
  }

  public static func encodePluginMessage(
    _ message: ExternalPluginMessage
  ) throws(ExternalPluginWireError) -> Data {
    let envelope: PluginEnvelope =
      switch message {
      case .ready(let sdkVersion):
        PluginEnvelope(type: "ready", sdkVersion: sdkVersion)
      case .publishActivity(let activity):
        PluginEnvelope(
          type: "publishActivity",
          id: activity.id,
          title: activity.title,
          contentText: activity.contentText,
          systemImage: activity.systemImage,
          priority: activity.priority.rawValue
        )
      case .clearActivity(let id):
        PluginEnvelope(type: "clearActivity", id: id)
      case .registerCommands(let commands):
        PluginEnvelope(type: "registerCommands", commands: commands)
      case .clearCommands:
        PluginEnvelope(type: "clearCommands")
      case .setExpandedText(let title, let body):
        PluginEnvelope(type: "setExpandedText", title: title, body: body)
      case .log(let level, let text):
        PluginEnvelope(type: "log", level: level.rawValue, message: text)
      }
    let encoded: Data
    do {
      encoded = try JSONEncoder().encode(envelope)
    } catch {
      throw .invalidJSON(error.localizedDescription)
    }
    var line = encoded
    line.append(0x0A)
    guard line.count <= maxLineBytes else {
      throw .lineTooLong(line.count)
    }
    return line
  }

  public static func decodePluginMessage(
    fromLine line: Data
  ) throws(ExternalPluginWireError) -> ExternalPluginMessage {
    let trimmed = try validateAndTrimLine(line)
    let envelope: PluginEnvelope
    do {
      envelope = try JSONDecoder().decode(PluginEnvelope.self, from: trimmed)
    } catch {
      throw .invalidJSON(error.localizedDescription)
    }

    switch envelope.type {
    case "ready":
      guard let sdkVersion = envelope.sdkVersion, !sdkVersion.isEmpty else {
        throw .invalidPayload("ready requires 'sdkVersion'.")
      }
      return .ready(sdkVersion: sdkVersion)

    case "publishActivity":
      guard
        let rawID = envelope.id,
        let rawTitle = envelope.title,
        let rawContent = envelope.contentText,
        let rawImage = envelope.systemImage
      else {
        throw .invalidPayload(
          "publishActivity requires 'id', 'title', 'contentText', and 'systemImage'.")
      }
      let id = try sanitizeRequired(
        rawID, field: "id", maxLength: maxIdentifierLength, allowEmojiZWJ: false)
      let title = try sanitizeRequired(rawTitle, field: "title", maxLength: maxTitleLength)
      let content = try sanitizeRequired(
        rawContent, field: "contentText", maxLength: maxContentTextLength)
      let image = try sanitizeSymbolName(rawImage)
      let priority: LiveActivityPriority
      if let rawPriority = envelope.priority {
        guard let parsed = LiveActivityPriority(rawValue: rawPriority) else {
          throw .invalidPayload("Unknown activity priority \(rawPriority).")
        }
        // External plugins cannot publish `.critical` activities because critical bypasses
        // macOS Focus filters.
        priority = min(parsed, .timeSensitive)
      } else {
        priority = .standard
      }
      return .publishActivity(
        ExternalPluginMessage.ActivityPayload(
          id: id,
          title: title,
          contentText: content,
          systemImage: image,
          priority: priority
        )
      )

    case "clearActivity":
      guard let rawID = envelope.id else {
        throw .invalidPayload("clearActivity requires 'id'.")
      }
      let id = try sanitizeRequired(
        rawID, field: "id", maxLength: maxIdentifierLength, allowEmojiZWJ: false)
      return .clearActivity(id: id)

    case "registerCommands":
      guard let rawCommands = envelope.commands else {
        throw .invalidPayload("registerCommands requires 'commands'.")
      }
      guard rawCommands.count <= maxCommandsPerPlugin else {
        throw .invalidPayload("Too many commands (\(rawCommands.count) > \(maxCommandsPerPlugin)).")
      }
      var seenKeys: Set<String> = []
      var sanitized: [ExternalPluginMessage.CommandPayload] = []
      sanitized.reserveCapacity(rawCommands.count)
      for command in rawCommands {
        let key = try sanitizeRequired(
          command.key, field: "key", maxLength: maxIdentifierLength, allowEmojiZWJ: false)
        guard seenKeys.insert(key).inserted else {
          throw .invalidPayload("Duplicate command key '\(key)'.")
        }
        let title = try sanitizeRequired(command.title, field: "title", maxLength: maxTitleLength)
        let image = try sanitizeSymbolName(command.systemImage)
        guard command.keywords.count <= maxKeywordsPerCommand else {
          throw .invalidPayload("Command '\(key)' exceeds keyword limit.")
        }
        let keywords = command.keywords.compactMap { keyword -> String? in
          let clean = ExternalPluginManifest.stripControlCharacters(from: keyword)
            .trimmingCharacters(in: .whitespacesAndNewlines)
          guard !clean.isEmpty, clean.count <= maxTitleLength else { return nil }
          return clean
        }
        sanitized.append(
          ExternalPluginMessage.CommandPayload(
            key: key,
            title: title,
            keywords: keywords,
            systemImage: image
          )
        )
      }
      return .registerCommands(sanitized)

    case "clearCommands":
      return .clearCommands

    case "setExpandedText":
      guard let rawTitle = envelope.title, let rawBody = envelope.body else {
        throw .invalidPayload("setExpandedText requires 'title' and 'body'.")
      }
      let title = try sanitizeRequired(rawTitle, field: "title", maxLength: maxTitleLength)
      let body = ExternalPluginManifest.stripControlCharacters(from: rawBody, allowNewlines: true)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard body.count <= maxExpandedBodyLength else {
        throw .invalidPayload("Expanded text body exceeds \(maxExpandedBodyLength) characters.")
      }
      return .setExpandedText(title: title, body: body)

    case "log":
      guard let rawLevel = envelope.level, let rawMessage = envelope.message else {
        throw .invalidPayload("log requires 'level' and 'message'.")
      }
      guard let level = ExternalPluginMessage.LogLevel(rawValue: rawLevel) else {
        throw .invalidPayload("Unknown log level '\(rawLevel)'.")
      }
      let message = String(
        ExternalPluginManifest.stripControlCharacters(from: rawMessage)
          .prefix(maxLogMessageLength)
      )
      return .log(level: level, message: message)

    default:
      throw .unknownMessageType(envelope.type)
    }
  }

  private static func validateAndTrimLine(_ line: Data) throws(ExternalPluginWireError) -> Data {
    guard line.count <= maxLineBytes else {
      throw .lineTooLong(line.count)
    }
    var trimmed = line
    while let last = trimmed.last, last == 0x0A || last == 0x0D {
      trimmed.removeLast()
    }
    guard !trimmed.isEmpty else {
      throw .emptyLine
    }
    return trimmed
  }

  private static func sanitizeRequired(
    _ value: String,
    field: String,
    maxLength: Int,
    allowEmojiZWJ: Bool = true
  ) throws(ExternalPluginWireError) -> String {
    let cleaned = ExternalPluginManifest.stripControlCharacters(
      from: value, allowEmojiZWJ: allowEmojiZWJ
    ).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleaned.isEmpty else {
      throw .invalidPayload("Invalid '\(field)': must not be empty.")
    }
    guard cleaned.count <= maxLength else {
      throw .invalidPayload(
        "Invalid '\(field)': exceeds maximum length of \(maxLength) characters.")
    }
    return cleaned
  }

  private static func sanitizeSymbolName(_ value: String) throws(ExternalPluginWireError) -> String
  {
    guard !value.isEmpty, value.count <= ExternalPluginManifest.maxSystemImageLength else {
      throw .invalidPayload("Invalid systemImage '\(value)'.")
    }
    for scalar in value.unicodeScalars {
      let v = scalar.value
      let isAlphaNum =
        (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A)
      guard isAlphaNum || scalar == "." || scalar == "_" || scalar == "-" else {
        throw .invalidPayload("Invalid systemImage '\(value)'.")
      }
    }
    return value
  }

  private struct HostEnvelope: Codable {
    let type: String
    let key: String?
  }

  private struct PluginEnvelope: Codable {
    let type: String
    var sdkVersion: String?
    var id: String?
    var title: String?
    var contentText: String?
    var systemImage: String?
    var priority: Int?
    var commands: [ExternalPluginMessage.CommandPayload]?
    var body: String?
    var level: String?
    var message: String?
  }
}

/// Incrementally splits raw stdout bytes into newline-delimited frames while enforcing a strict
/// maximum line size before newline arrival so oversized output cannot exhaust memory.
public struct ExternalPluginLineBuffer: Sendable {
  public let maxLineBytes: Int
  private var buffer = Data()

  public init(maxLineBytes: Int = ExternalPluginWireCodec.maxLineBytes) {
    self.maxLineBytes = maxLineBytes
  }

  public mutating func append(_ chunk: Data) throws(ExternalPluginWireError) -> [Data] {
    var lines: [Data] = []
    var start = chunk.startIndex

    while let newlineIndex = chunk[start...].firstIndex(of: 0x0A) {
      let segment = chunk[start..<newlineIndex]
      let total = buffer.count + segment.count
      if total > maxLineBytes {
        buffer.removeAll(keepingCapacity: false)
        throw .lineTooLong(total)
      }
      var line = buffer
      line.append(contentsOf: segment)
      buffer.removeAll(keepingCapacity: true)
      if let last = line.last, last == 0x0D {
        line.removeLast()
      }
      if !line.isEmpty {
        lines.append(line)
      }
      start = chunk.index(after: newlineIndex)
    }

    let remainder = chunk[start...]
    if buffer.count + remainder.count > maxLineBytes {
      let total = buffer.count + remainder.count
      buffer.removeAll(keepingCapacity: false)
      throw .lineTooLong(total)
    }
    buffer.append(contentsOf: remainder)
    return lines
  }
}
