import Foundation

/// Minimal standalone Notch Hub external plugin speaking newline-delimited JSON over stdin/stdout.
///
/// Protocol lifecycle:
/// 1. Emit `ready` with the targeted `NotchPluginSDK` version immediately on startup.
/// 2. Wait for `start` from the host, then register commands, publish a Live Activity, and set
///    the expanded card text.
/// 3. Respond to `performCommand` and exit cleanly on `stop` or stdin EOF.
private struct CommandPayload: Codable {
  let key: String
  let title: String
  let keywords: [String]
  let systemImage: String
}

private struct HostMessage: Decodable {
  let type: String
  let key: String?
}

private struct OutgoingMessage: Encodable {
  let type: String
  var sdkVersion: String?
  var id: String?
  var title: String?
  var contentText: String?
  var systemImage: String?
  var priority: Int?
  var commands: [CommandPayload]?
  var body: String?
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

// 1. Handshake with the host SDK version.
send(OutgoingMessage(type: "ready", sdkVersion: "1.0.0"))

var pingCount = 0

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
          )
        ]
      )
    )
    send(
      OutgoingMessage(
        type: "publishActivity",
        id: "status",
        title: "Sample Plugin",
        contentText: "Ready",
        systemImage: "sparkles",
        priority: 1
      )
    )
    send(
      OutgoingMessage(
        type: "setExpandedText",
        title: "Sample External Plugin",
        body: "Running in an isolated process.\nUse the Command Palette to increment the counter."
      )
    )

  case "performCommand":
    if msg.key == "ping" {
      pingCount += 1
      send(
        OutgoingMessage(
          type: "publishActivity",
          id: "status",
          title: "Sample Plugin",
          contentText: "Pings: \(pingCount)",
          systemImage: "sparkles",
          priority: 1
        )
      )
      send(
        OutgoingMessage(
          type: "setExpandedText",
          title: "Sample External Plugin",
          body: "Command 'ping' executed \(pingCount) time(s)."
        )
      )
    }

  case "stop":
    send(OutgoingMessage(type: "clearActivity", id: "status"))
    send(OutgoingMessage(type: "clearCommands"))
    exit(0)

  default:
    send(OutgoingMessage(type: "log", level: "debug", message: "Unknown command: \(msg.type)"))
  }
}
