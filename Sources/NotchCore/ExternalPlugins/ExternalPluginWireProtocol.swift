import Foundation
import NotchPluginSDK

/// A typed preference value exchanged between Notch Hub and an external plugin (SDK `1.2.0+`).
public enum ExternalPluginSettingValue: Codable, Equatable, Sendable {
  case bool(Bool)
  case string(String)
  case number(Double)

  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    if let boolValue = try? container.decode(Bool.self) {
      self = .bool(boolValue)
    } else if let numberValue = try? container.decode(Double.self) {
      guard numberValue.isFinite else {
        throw DecodingError.dataCorruptedError(
          in: container, debugDescription: "Setting number must be finite.")
      }
      self = .number(numberValue)
    } else if let stringValue = try? container.decode(String.self) {
      self = .string(stringValue)
    } else {
      throw DecodingError.typeMismatch(
        ExternalPluginSettingValue.self,
        DecodingError.Context(
          codingPath: decoder.codingPath,
          debugDescription: "Expected Bool, finite Double, or String setting value."))
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .bool(let value):
      try container.encode(value)
    case .number(let value):
      guard value.isFinite else {
        throw EncodingError.invalidValue(
          value,
          EncodingError.Context(
            codingPath: encoder.codingPath,
            debugDescription: "Setting number must be finite."))
      }
      try container.encode(value)
    case .string(let value):
      try container.encode(value)
    }
  }
}

/// Messages sent from the Notch Hub host to an external plugin process over stdin (NDJSON).
public enum ExternalPluginHostMessage: Equatable, Sendable {
  case start
  case stop
  case performCommand(key: String)
  case updateSetting(key: String, value: ExternalPluginSettingValue)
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

  public struct CardRow: Codable, Equatable, Sendable {
    public let label: String
    public let value: String
    public let systemImage: String?

    public init(label: String, value: String, systemImage: String? = nil) {
      self.label = label
      self.value = value
      self.systemImage = systemImage
    }
  }

  public struct CardProgress: Codable, Equatable, Sendable {
    public let label: String
    public let value: Double
    public let detail: String?

    public init(label: String, value: Double, detail: String? = nil) {
      self.label = label
      self.value = value
      self.detail = detail
    }
  }

  public enum ActionStyle: String, Codable, Equatable, Sendable {
    case `default`
    case prominent
    case destructive
  }

  public struct CardAction: Codable, Equatable, Sendable {
    public let title: String
    public let commandKey: String
    public let systemImage: String?
    public let style: ActionStyle

    public init(
      title: String,
      commandKey: String,
      systemImage: String? = nil,
      style: ActionStyle = .default
    ) {
      self.title = title
      self.commandKey = commandKey
      self.systemImage = systemImage
      self.style = style
    }

    private enum CodingKeys: String, CodingKey {
      case title
      case commandKey
      case systemImage
      case style
    }

    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      title = try container.decode(String.self, forKey: .title)
      commandKey = try container.decode(String.self, forKey: .commandKey)
      systemImage = try container.decodeIfPresent(String.self, forKey: .systemImage)
      style = try container.decodeIfPresent(ActionStyle.self, forKey: .style) ?? .default
    }
  }

  public struct ExpandedCardPayload: Codable, Equatable, Sendable {
    public let title: String
    public let subtitle: String?
    public let body: String?
    public let rows: [CardRow]
    public let progress: CardProgress?
    public let actions: [CardAction]

    public init(
      title: String,
      subtitle: String? = nil,
      body: String? = nil,
      rows: [CardRow] = [],
      progress: CardProgress? = nil,
      actions: [CardAction] = []
    ) {
      self.title = title
      self.subtitle = subtitle
      self.body = body
      self.rows = rows
      self.progress = progress
      self.actions = actions
    }

    private enum CodingKeys: String, CodingKey {
      case title
      case subtitle
      case body
      case rows
      case progress
      case actions
    }

    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      title = try container.decode(String.self, forKey: .title)
      subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle)
      body = try container.decodeIfPresent(String.self, forKey: .body)
      rows = try container.decodeIfPresent([CardRow].self, forKey: .rows) ?? []
      progress = try container.decodeIfPresent(CardProgress.self, forKey: .progress)
      actions = try container.decodeIfPresent([CardAction].self, forKey: .actions) ?? []
    }
  }

  public enum SettingFieldKind: Codable, Equatable, Sendable {
    case toggle(defaultValue: Bool)
    case text(defaultValue: String, placeholder: String?)
    case choice(options: [String], defaultValue: String)

    private enum CodingKeys: String, CodingKey {
      case type
      case defaultValue
      case placeholder
      case options
    }

    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      let type = try container.decode(String.self, forKey: .type)
      switch type {
      case "toggle":
        let defaultValue = try container.decode(Bool.self, forKey: .defaultValue)
        self = .toggle(defaultValue: defaultValue)
      case "text":
        let defaultValue = try container.decode(String.self, forKey: .defaultValue)
        let placeholder = try container.decodeIfPresent(String.self, forKey: .placeholder)
        self = .text(defaultValue: defaultValue, placeholder: placeholder)
      case "choice":
        let options = try container.decode([String].self, forKey: .options)
        let defaultValue = try container.decode(String.self, forKey: .defaultValue)
        self = .choice(options: options, defaultValue: defaultValue)
      default:
        throw DecodingError.dataCorruptedError(
          forKey: .type, in: container, debugDescription: "Unknown setting field kind '\(type)'.")
      }
    }

    public func encode(to encoder: any Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      switch self {
      case .toggle(let defaultValue):
        try container.encode("toggle", forKey: .type)
        try container.encode(defaultValue, forKey: .defaultValue)
      case .text(let defaultValue, let placeholder):
        try container.encode("text", forKey: .type)
        try container.encode(defaultValue, forKey: .defaultValue)
        try container.encodeIfPresent(placeholder, forKey: .placeholder)
      case .choice(let options, let defaultValue):
        try container.encode("choice", forKey: .type)
        try container.encode(options, forKey: .options)
        try container.encode(defaultValue, forKey: .defaultValue)
      }
    }
  }

  public struct SettingFieldPayload: Codable, Equatable, Sendable {
    public let key: String
    public let title: String
    public let summary: String?
    public let kind: SettingFieldKind

    public init(
      key: String,
      title: String,
      summary: String? = nil,
      kind: SettingFieldKind
    ) {
      self.key = key
      self.title = title
      self.summary = summary
      self.kind = kind
    }
  }

  case ready(sdkVersion: String)
  case publishActivity(ActivityPayload)
  case clearActivity(id: String)
  case registerCommands([CommandPayload])
  case clearCommands
  case setExpandedText(title: String, body: String)
  case setExpandedCard(ExpandedCardPayload)
  case registerSettings([SettingFieldPayload])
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
  public static let maxCardRows = 16
  public static let maxCardActions = 8
  public static let maxSettingsFields = 16
  public static let maxChoiceOptions = 16
  public static let maxSettingStringLength = 1024
  public static let maxSettingPlaceholderLength = 120
  public static let maxSettingSummaryLength = 240

  public static func encodeHostMessage(
    _ message: ExternalPluginHostMessage
  ) throws(ExternalPluginWireError) -> Data {
    let envelope: HostEnvelope
    switch message {
    case .start:
      envelope = HostEnvelope(type: "start", key: nil, value: nil)
    case .stop:
      envelope = HostEnvelope(type: "stop", key: nil, value: nil)
    case .performCommand(let key):
      envelope = HostEnvelope(type: "performCommand", key: key, value: nil)
    case .updateSetting(let key, let value):
      let cleanKey = try sanitizeRequired(
        key, field: "key", maxLength: maxIdentifierLength, allowEmojiZWJ: false)
      try validateSettingValue(value)
      envelope = HostEnvelope(type: "updateSetting", key: cleanKey, value: value)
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
    case "updateSetting":
      guard let rawKey = envelope.key, let rawValue = envelope.value else {
        throw .invalidPayload("updateSetting requires 'key' and 'value'.")
      }
      let key = try sanitizeRequired(
        rawKey, field: "key", maxLength: maxIdentifierLength, allowEmojiZWJ: false)
      let value = try sanitizeSettingValue(rawValue)
      return .updateSetting(key: key, value: value)
    default:
      throw .unknownMessageType(envelope.type)
    }
  }

  public static func encodePluginMessage(
    _ message: ExternalPluginMessage
  ) throws(ExternalPluginWireError) -> Data {
    let envelope: PluginEnvelope
    switch message {
    case .ready(let sdkVersion):
      envelope = PluginEnvelope(type: "ready", sdkVersion: sdkVersion)
    case .publishActivity(let activity):
      envelope = PluginEnvelope(
        type: "publishActivity",
        id: activity.id,
        title: activity.title,
        contentText: activity.contentText,
        systemImage: activity.systemImage,
        priority: activity.priority.rawValue
      )
    case .clearActivity(let id):
      envelope = PluginEnvelope(type: "clearActivity", id: id)
    case .registerCommands(let commands):
      envelope = PluginEnvelope(type: "registerCommands", commands: commands)
    case .clearCommands:
      envelope = PluginEnvelope(type: "clearCommands")
    case .setExpandedText(let title, let body):
      envelope = PluginEnvelope(type: "setExpandedText", title: title, body: body)
    case .setExpandedCard(let payload):
      if let progress = payload.progress, !progress.value.isFinite {
        throw .invalidPayload("Card progress value must be finite.")
      }
      envelope = PluginEnvelope(
        type: "setExpandedCard",
        title: payload.title,
        subtitle: payload.subtitle,
        body: payload.body,
        rows: payload.rows,
        progress: payload.progress,
        actions: payload.actions
      )
    case .registerSettings(let fields):
      envelope = PluginEnvelope(type: "registerSettings", fields: fields)
    case .log(let level, let text):
      envelope = PluginEnvelope(type: "log", level: level.rawValue, message: text)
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

    case "setExpandedCard":
      return .setExpandedCard(try decodeExpandedCard(from: envelope))

    case "registerSettings":
      return .registerSettings(try decodeSettingsFields(from: envelope))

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

  private static func decodeExpandedCard(
    from envelope: PluginEnvelope
  ) throws(ExternalPluginWireError) -> ExternalPluginMessage.ExpandedCardPayload {
    guard let rawTitle = envelope.title else {
      throw .invalidPayload("setExpandedCard requires 'title'.")
    }
    let title = try sanitizeRequired(rawTitle, field: "title", maxLength: maxTitleLength)
    let subtitle = try sanitizeOptional(
      envelope.subtitle, field: "subtitle", maxLength: maxContentTextLength)
    let body: String?
    if let rawBody = envelope.body {
      let cleaned = ExternalPluginManifest.stripControlCharacters(
        from: rawBody, allowNewlines: true
      ).trimmingCharacters(in: .whitespacesAndNewlines)
      guard cleaned.count <= maxExpandedBodyLength else {
        throw .invalidPayload("Expanded card body exceeds \(maxExpandedBodyLength) characters.")
      }
      body = cleaned.isEmpty ? nil : cleaned
    } else {
      body = nil
    }

    let rawRows = envelope.rows ?? []
    guard rawRows.count <= maxCardRows else {
      throw .invalidPayload("Too many card rows (\(rawRows.count) > \(maxCardRows)).")
    }
    var rows: [ExternalPluginMessage.CardRow] = []
    rows.reserveCapacity(rawRows.count)
    for row in rawRows {
      let label = try sanitizeRequired(row.label, field: "label", maxLength: maxTitleLength)
      let value = try sanitizeRequired(row.value, field: "value", maxLength: maxContentTextLength)
      let systemImage = try row.systemImage.map(sanitizeSymbolName)
      rows.append(
        ExternalPluginMessage.CardRow(label: label, value: value, systemImage: systemImage))
    }

    let progress: ExternalPluginMessage.CardProgress?
    if let rawProgress = envelope.progress {
      guard rawProgress.value.isFinite else {
        throw .invalidPayload("Card progress value must be finite.")
      }
      let label = try sanitizeRequired(rawProgress.label, field: "label", maxLength: maxTitleLength)
      let clamped = min(max(rawProgress.value, 0), 1)
      let detail = try sanitizeOptional(
        rawProgress.detail, field: "detail", maxLength: maxContentTextLength)
      progress = ExternalPluginMessage.CardProgress(label: label, value: clamped, detail: detail)
    } else {
      progress = nil
    }

    let rawActions = envelope.actions ?? []
    guard rawActions.count <= maxCardActions else {
      throw .invalidPayload("Too many card actions (\(rawActions.count) > \(maxCardActions)).")
    }
    var actions: [ExternalPluginMessage.CardAction] = []
    actions.reserveCapacity(rawActions.count)
    for action in rawActions {
      let actionTitle = try sanitizeRequired(
        action.title, field: "title", maxLength: maxTitleLength)
      let commandKey = try sanitizeRequired(
        action.commandKey, field: "commandKey", maxLength: maxIdentifierLength,
        allowEmojiZWJ: false)
      let systemImage = try action.systemImage.map(sanitizeSymbolName)
      actions.append(
        ExternalPluginMessage.CardAction(
          title: actionTitle,
          commandKey: commandKey,
          systemImage: systemImage,
          style: action.style
        ))
    }

    return ExternalPluginMessage.ExpandedCardPayload(
      title: title,
      subtitle: subtitle,
      body: body,
      rows: rows,
      progress: progress,
      actions: actions
    )
  }

  private static func decodeSettingsFields(
    from envelope: PluginEnvelope
  ) throws(ExternalPluginWireError) -> [ExternalPluginMessage.SettingFieldPayload] {
    guard let rawFields = envelope.fields else {
      throw .invalidPayload("registerSettings requires 'fields'.")
    }
    guard rawFields.count <= maxSettingsFields else {
      throw .invalidPayload(
        "Too many settings fields (\(rawFields.count) > \(maxSettingsFields)).")
    }

    var seenKeys: Set<String> = []
    var fields: [ExternalPluginMessage.SettingFieldPayload] = []
    fields.reserveCapacity(rawFields.count)

    for field in rawFields {
      let key = try sanitizeRequired(
        field.key, field: "key", maxLength: maxIdentifierLength, allowEmojiZWJ: false)
      guard seenKeys.insert(key).inserted else {
        throw .invalidPayload("Duplicate setting key '\(key)'.")
      }
      let title = try sanitizeRequired(field.title, field: "title", maxLength: maxTitleLength)
      let summary = try sanitizeOptional(
        field.summary, field: "summary", maxLength: maxSettingSummaryLength)
      let kind: ExternalPluginMessage.SettingFieldKind
      switch field.kind {
      case .toggle(let defaultValue):
        kind = .toggle(defaultValue: defaultValue)
      case .text(let rawDefault, let rawPlaceholder):
        let defaultValue = ExternalPluginManifest.stripControlCharacters(from: rawDefault)
        guard defaultValue.count <= maxSettingStringLength else {
          throw .invalidPayload(
            "Setting '\(key)' default value exceeds \(maxSettingStringLength) characters.")
        }
        let placeholder = try sanitizeOptional(
          rawPlaceholder, field: "placeholder", maxLength: maxSettingPlaceholderLength)
        kind = .text(defaultValue: defaultValue, placeholder: placeholder)
      case .choice(let rawOptions, let rawDefault):
        guard !rawOptions.isEmpty, rawOptions.count <= maxChoiceOptions else {
          throw .invalidPayload(
            "Choice setting '\(key)' requires between 1 and \(maxChoiceOptions) options.")
        }
        var seenOptions: Set<String> = []
        var options: [String] = []
        options.reserveCapacity(rawOptions.count)
        for rawOption in rawOptions {
          let option = try sanitizeRequired(
            rawOption, field: "option", maxLength: maxTitleLength)
          guard seenOptions.insert(option).inserted else {
            throw .invalidPayload("Choice setting '\(key)' has duplicate option '\(option)'.")
          }
          options.append(option)
        }
        let defaultValue = try sanitizeRequired(
          rawDefault, field: "defaultValue", maxLength: maxTitleLength)
        guard seenOptions.contains(defaultValue) else {
          throw .invalidPayload(
            "Choice setting '\(key)' default '\(defaultValue)' is not in options.")
        }
        kind = .choice(options: options, defaultValue: defaultValue)
      }
      fields.append(
        ExternalPluginMessage.SettingFieldPayload(
          key: key,
          title: title,
          summary: summary,
          kind: kind
        ))
    }

    return fields
  }

  private static func validateSettingValue(
    _ value: ExternalPluginSettingValue
  ) throws(ExternalPluginWireError) {
    switch value {
    case .bool:
      break
    case .number(let number):
      guard number.isFinite else {
        throw .invalidPayload("Setting number must be finite.")
      }
    case .string(let text):
      guard text.count <= maxSettingStringLength else {
        throw .invalidPayload("Setting string exceeds \(maxSettingStringLength) characters.")
      }
    }
  }

  private static func sanitizeSettingValue(
    _ value: ExternalPluginSettingValue
  ) throws(ExternalPluginWireError) -> ExternalPluginSettingValue {
    switch value {
    case .bool(let flag):
      return .bool(flag)
    case .number(let number):
      guard number.isFinite else {
        throw .invalidPayload("Setting number must be finite.")
      }
      return .number(number)
    case .string(let rawText):
      let clean = ExternalPluginManifest.stripControlCharacters(from: rawText)
      guard clean.count <= maxSettingStringLength else {
        throw .invalidPayload("Setting string exceeds \(maxSettingStringLength) characters.")
      }
      return .string(clean)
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

  private static func sanitizeOptional(
    _ value: String?,
    field: String,
    maxLength: Int,
    allowEmojiZWJ: Bool = true
  ) throws(ExternalPluginWireError) -> String? {
    guard let value else { return nil }
    let cleaned = ExternalPluginManifest.stripControlCharacters(
      from: value, allowEmojiZWJ: allowEmojiZWJ
    ).trimmingCharacters(in: .whitespacesAndNewlines)
    guard cleaned.count <= maxLength else {
      throw .invalidPayload(
        "Invalid '\(field)': exceeds maximum length of \(maxLength) characters.")
    }
    return cleaned.isEmpty ? nil : cleaned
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
    let value: ExternalPluginSettingValue?
  }

  private struct PluginEnvelope: Codable {
    let type: String
    var sdkVersion: String?
    var id: String?
    var title: String?
    var subtitle: String?
    var contentText: String?
    var systemImage: String?
    var priority: Int?
    var commands: [ExternalPluginMessage.CommandPayload]?
    var body: String?
    var rows: [ExternalPluginMessage.CardRow]?
    var progress: ExternalPluginMessage.CardProgress?
    var actions: [ExternalPluginMessage.CardAction]?
    var fields: [ExternalPluginMessage.SettingFieldPayload]?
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
