import Foundation

/// Minimal standalone Notch Hub external plugin speaking newline-delimited JSON over stdin/stdout.
///
/// Demonstrates `NotchPluginSDK` 1.2.0 features while keeping the wire format simple and
/// dependency-free:
/// 1. Emit `ready` with `"sdkVersion": "1.2.0"` immediately on startup.
/// 2. Wait for `start` from the host, register commands and declarative settings, publish a Live
///    Activity, and render a rich expanded card with progress, rows, and action buttons.
/// 3. Handle `performCommand`, `updateSetting`, and exit cleanly on `stop` or stdin EOF.
private struct CommandPayload: Codable {
  let key: String
  let title: String
  let keywords: [String]
  let systemImage: String
}

private struct CardRowPayload: Codable {
  let label: String
  let value: String
  let systemImage: String?
}

private struct CardProgressPayload: Codable {
  let label: String
  let value: Double
  let detail: String?
}

private struct CardActionPayload: Codable {
  let title: String
  let commandKey: String
  let systemImage: String?
  let style: String
}

private struct SettingFieldPayload: Encodable {
  let key: String
  let title: String
  let summary: String?
  let kind: SettingKindPayload
}

private enum SettingKindPayload: Encodable {
  case toggle(defaultValue: Bool)
  case text(defaultValue: String, placeholder: String?)
  case choice(options: [String], defaultValue: String)

  private enum CodingKeys: String, CodingKey {
    case type
    case defaultValue
    case placeholder
    case options
  }

  func encode(to encoder: any Encoder) throws {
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

private enum SettingValue: Decodable {
  case bool(Bool)
  case number(Double)
  case string(String)

  init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    if let boolValue = try? container.decode(Bool.self) {
      self = .bool(boolValue)
    } else if let numberValue = try? container.decode(Double.self) {
      self = .number(numberValue)
    } else if let stringValue = try? container.decode(String.self) {
      self = .string(stringValue)
    } else {
      throw DecodingError.typeMismatch(
        SettingValue.self,
        DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Unsupported value")
      )
    }
  }
}

private struct HostMessage: Decodable {
  let type: String
  let key: String?
  let value: SettingValue?
}

private struct OutgoingMessage: Encodable {
  let type: String
  var sdkVersion: String?
  var id: String?
  var title: String?
  var subtitle: String?
  var contentText: String?
  var systemImage: String?
  var priority: Int?
  var commands: [CommandPayload]?
  var body: String?
  var rows: [CardRowPayload]?
  var progress: CardProgressPayload?
  var actions: [CardActionPayload]?
  var fields: [SettingFieldPayload]?
  var level: String?
  var message: String?
}

private let encoder = JSONEncoder()
private let decoder = JSONDecoder()

private func send(_ message: OutgoingMessage) {
  guard var data = try? encoder.encode(message) else { return }
  data.append(0x0A)
  FileHandle.standardOutput.write(data)
}

private var pingCount = 0
private var showProgress = true
private var greeting = "Running in an isolated process."
private var statusMode = "Compact"

@MainActor
private func publishState() {
  let activityText = pingCount == 0 ? "Ready" : "Pings: \(pingCount)"
  send(
    OutgoingMessage(
      type: "publishActivity",
      id: "status",
      title: "Sample Plugin",
      contentText: activityText,
      systemImage: "sparkles",
      priority: 1
    )
  )

  let progressFraction = min(Double(pingCount % 10) / 10.0, 1.0)
  send(
    OutgoingMessage(
      type: "setExpandedCard",
      title: "Sample External Plugin",
      subtitle: "\(statusMode) · SDK 1.2.0",
      body: "\(greeting)\nUse the buttons below or the Command Palette to interact.",
      rows: [
        CardRowPayload(label: "Count", value: "\(pingCount)", systemImage: "number"),
        CardRowPayload(label: "Mode", value: statusMode, systemImage: "slider.horizontal.3"),
      ],
      progress: showProgress
        ? CardProgressPayload(
          label: "Cycle Progress",
          value: progressFraction,
          detail: "\(Int((progressFraction * 100).rounded()))%"
        )
        : nil,
      actions: [
        CardActionPayload(
          title: "Increment",
          commandKey: "ping",
          systemImage: "plus",
          style: "prominent"
        ),
        CardActionPayload(
          title: "Reset",
          commandKey: "reset",
          systemImage: "arrow.counterclockwise",
          style: "destructive"
        ),
      ]
    )
  )
}

// 1. Handshake with the host SDK version.
send(OutgoingMessage(type: "ready", sdkVersion: "1.2.0"))

// 2. Event-driven stdin loop (zero idle polling).
while let line = readLine(strippingNewline: true) {
  guard let data = line.data(using: .utf8),
    let msg = try? decoder.decode(HostMessage.self, from: data)
  else {
    send(OutgoingMessage(type: "log", level: "warning", message: "Ignored malformed host frame."))
    continue
  }

  switch msg.type {
  case "start":
    send(
      OutgoingMessage(
        type: "registerCommands",
        commands: [
          CommandPayload(
            key: "ping",
            title: "Sample Plugin: Increment Counter",
            keywords: ["sample", "external", "ping"],
            systemImage: "sparkles"
          ),
          CommandPayload(
            key: "reset",
            title: "Sample Plugin: Reset Counter",
            keywords: ["sample", "external", "reset"],
            systemImage: "arrow.counterclockwise"
          ),
        ]
      )
    )
    send(
      OutgoingMessage(
        type: "registerSettings",
        fields: [
          SettingFieldPayload(
            key: "showProgress",
            title: "Show cycle progress",
            summary: "Display the progress bar in the expanded notch card.",
            kind: .toggle(defaultValue: true)
          ),
          SettingFieldPayload(
            key: "greeting",
            title: "Card greeting",
            summary: "Text shown in the expanded card body.",
            kind: .text(defaultValue: greeting, placeholder: "Enter a greeting")
          ),
          SettingFieldPayload(
            key: "mode",
            title: "Display mode",
            summary: "Label shown in the card subtitle and rows.",
            kind: .choice(options: ["Compact", "Detailed"], defaultValue: "Compact")
          ),
        ]
      )
    )
    publishState()

  case "performCommand":
    if msg.key == "ping" {
      pingCount += 1
      publishState()
    } else if msg.key == "reset" {
      pingCount = 0
      publishState()
    }

  case "updateSetting":
    guard let key = msg.key, let value = msg.value else { continue }
    switch (key, value) {
    case ("showProgress", .bool(let flag)):
      showProgress = flag
    case ("greeting", .string(let text)):
      greeting = text.isEmpty ? "Running in an isolated process." : text
    case ("mode", .string(let mode)):
      statusMode = mode
    default:
      break
    }
    publishState()

  case "stop":
    send(OutgoingMessage(type: "clearActivity", id: "status"))
    send(OutgoingMessage(type: "clearCommands"))
    exit(0)

  default:
    send(OutgoingMessage(type: "log", level: "debug", message: "Unknown command: \(msg.type)"))
  }
}
