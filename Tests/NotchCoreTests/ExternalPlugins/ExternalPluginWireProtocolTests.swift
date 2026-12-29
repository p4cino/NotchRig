import Foundation
import NotchCore
import NotchPluginSDK
import Testing

@Suite("ExternalPluginWireProtocol")
struct ExternalPluginWireProtocolTests {
  @Test("Round-trips all host-to-plugin messages")
  func roundTripHostMessages() throws {
    let messages: [ExternalPluginHostMessage] = [
      .start,
      .stop,
      .performCommand(key: "refresh"),
      .updateSetting(key: "enabled", value: .bool(true)),
      .updateSetting(key: "label", value: .string("Custom")),
      .updateSetting(key: "interval", value: .number(2.5)),
    ]
    for message in messages {
      let encoded = try ExternalPluginWireCodec.encodeHostMessage(message)
      #expect(encoded.last == 0x0A)
      let decoded = try ExternalPluginWireCodec.decodeHostMessage(fromLine: encoded)
      #expect(decoded == message)
    }
  }

  @Test("Round-trips all plugin-to-host messages")
  func roundTripPluginMessages() throws {
    let messages: [ExternalPluginMessage] = [
      .ready(sdkVersion: "1.0.0"),
      .publishActivity(
        .init(
          id: "build",
          title: "Build",
          contentText: "Compiling",
          systemImage: "hammer",
          priority: .timeSensitive
        )),
      .clearActivity(id: "build"),
      .registerCommands([
        .init(key: "run", title: "Run Build", keywords: ["ci", "compile"], systemImage: "play")
      ]),
      .clearCommands,
      .setExpandedText(title: "Status", body: "Line 1\nLine 2"),
      .setExpandedCard(
        .init(
          title: "Build Status",
          subtitle: "main · 1m ago",
          body: "Step 1\nStep 2",
          rows: [
            .init(label: "Branch", value: "main", systemImage: "arrow.triangle.branch"),
            .init(label: "Jobs", value: "3/4"),
          ],
          progress: .init(label: "Compiling", value: 0.75, detail: "75%"),
          actions: [
            .init(
              title: "Retry", commandKey: "retry", systemImage: "arrow.clockwise", style: .prominent
            ),
            .init(title: "Cancel", commandKey: "cancel", style: .destructive),
            .init(title: "Logs", commandKey: "logs"),
          ]
        )
      ),
      .registerSettings([
        .init(
          key: "autoRefresh",
          title: "Auto Refresh",
          summary: "Refresh automatically.",
          kind: .toggle(defaultValue: true)
        ),
        .init(
          key: "endpoint",
          title: "Endpoint",
          kind: .text(defaultValue: "https://example.com", placeholder: "URL")
        ),
        .init(
          key: "density",
          title: "Density",
          summary: "Row spacing.",
          kind: .choice(options: ["Compact", "Comfortable"], defaultValue: "Compact")
        ),
      ]),
      .log(level: .info, message: "Started cleanly"),
    ]

    for message in messages {
      let encoded = try ExternalPluginWireCodec.encodePluginMessage(message)
      #expect(encoded.last == 0x0A)
      let decoded = try ExternalPluginWireCodec.decodePluginMessage(fromLine: encoded)
      #expect(decoded == message)
    }
  }

  @Test("Rejects malformed JSON, unknown type, and empty lines")
  func rejectsMalformedFrames() {
    #expect(throws: ExternalPluginWireError.emptyLine) {
      _ = try ExternalPluginWireCodec.decodePluginMessage(fromLine: Data("\n".utf8))
    }

    do {
      _ = try ExternalPluginWireCodec.decodePluginMessage(fromLine: Data("{bad".utf8))
      Issue.record("Expected malformed JSON error")
    } catch .invalidJSON {
      // expected
    } catch {
      Issue.record("Unexpected error: \(error)")
    }

    #expect(throws: ExternalPluginWireError.unknownMessageType("execShell")) {
      _ = try ExternalPluginWireCodec.decodePluginMessage(
        fromLine: Data(#"{"type":"execShell"}"#.utf8))
    }
  }

  @Test("Enforces 64 KiB maximum line length on decode and line buffer")
  func enforcesMaxLineLength() throws {
    let oversized = Data(repeating: 0x61, count: ExternalPluginWireCodec.maxLineBytes + 1)
    #expect(
      throws: ExternalPluginWireError.lineTooLong(ExternalPluginWireCodec.maxLineBytes + 1)
    ) {
      _ = try ExternalPluginWireCodec.decodePluginMessage(fromLine: oversized)
    }

    var buffer = ExternalPluginLineBuffer(maxLineBytes: 16)
    let first = try buffer.append(Data("hello ".utf8))
    #expect(first.isEmpty)
    let second = try buffer.append(Data("world\nsecond\n".utf8))
    #expect(second == [Data("hello world".utf8), Data("second".utf8)])

    // Verify exact total byte count is reported (buffered + segment) before clearing buffer.
    #expect(try buffer.append(Data(repeating: 0x41, count: 10)).isEmpty)
    #expect(throws: ExternalPluginWireError.lineTooLong(20)) {
      _ = try buffer.append(Data("0123456789\n".utf8))
    }
  }

  @Test("Strips bidi/format/separator characters, rejects duplicate command keys, clamps critical")
  func wireSanitizationAndCaps() throws {
    let dirtyActivity = try ExternalPluginWireCodec.encodePluginMessage(
      .publishActivity(
        .init(
          id: "job\u{202E}\u{200D}1",
          title: "Title\u{202E}\u{2066}\u{200B}\u{FEFF}\u{2028}\u{2029}!",
          contentText: "OK\u{200B}",
          systemImage: "sparkles",
          priority: .critical
        ))
    )
    let decoded = try ExternalPluginWireCodec.decodePluginMessage(fromLine: dirtyActivity)
    guard case .publishActivity(let payload) = decoded else {
      Issue.record("Expected publishActivity")
      return
    }
    #expect(payload.id == "job1")
    #expect(payload.title == "Title!")
    #expect(payload.contentText == "OK")
    #expect(payload.priority == .timeSensitive)

    let duplicateCommands = try ExternalPluginWireCodec.encodePluginMessage(
      .registerCommands([
        .init(key: "dup", title: "One", systemImage: "star"),
        .init(key: "dup", title: "Two", systemImage: "star"),
      ])
    )
    do {
      _ = try ExternalPluginWireCodec.decodePluginMessage(fromLine: duplicateCommands)
      Issue.record("Expected duplicate command key to be rejected")
    } catch .invalidPayload(let detail) {
      #expect(detail.contains("Duplicate"))
    }
  }

  @Test("Validates and sanitizes SDK 1.2.0 expanded cards and declarative settings")
  func validatesCardsAndSettings() throws {
    // Control chars stripped, progress clamped to 0...1, omitted style defaults to `.default`.
    let cardJSON = """
      {
        "type": "setExpandedCard",
        "title": "Card\\u202eTitle",
        "subtitle": "Sub\\u200b",
        "body": "Line 1\\u0007\\nLine 2",
        "rows": [{"label": "K\\u202e", "value": "V\\u200b", "systemImage": "gear"}],
        "progress": {"label": "P", "value": 1.8, "detail": "Done"},
        "actions": [{"title": "Go", "commandKey": "run\\u200dnow"}]
      }
      """
    let cardDecoded = try ExternalPluginWireCodec.decodePluginMessage(fromLine: Data(cardJSON.utf8))
    guard case .setExpandedCard(let card) = cardDecoded else {
      Issue.record("Expected setExpandedCard")
      return
    }
    #expect(card.title == "CardTitle")
    #expect(card.subtitle == "Sub")
    #expect(card.body == "Line 1\nLine 2")
    #expect(card.rows == [.init(label: "K", value: "V", systemImage: "gear")])
    #expect(card.progress == .init(label: "P", value: 1.0, detail: "Done"))
    #expect(card.actions == [.init(title: "Go", commandKey: "runnow", style: .default)])

    // Negative progress clamps to 0.
    let lowProgress = try ExternalPluginWireCodec.encodePluginMessage(
      .setExpandedCard(.init(title: "Low", progress: .init(label: "P", value: -0.4))))
    if case .setExpandedCard(let lowCard) =
      try ExternalPluginWireCodec.decodePluginMessage(fromLine: lowProgress)
    {
      #expect(lowCard.progress?.value == 0.0)
    } else {
      Issue.record("Expected setExpandedCard")
    }

    // NaN / Infinity progress rejected on encode.
    do {
      _ = try ExternalPluginWireCodec.encodePluginMessage(
        .setExpandedCard(.init(title: "Bad", progress: .init(label: "P", value: .nan))))
      Issue.record("Expected NaN progress to be rejected")
    } catch .invalidPayload(let detail) {
      #expect(detail.contains("finite"))
    }

    // Oversized rows rejected.
    let tooManyRows = (0...ExternalPluginWireCodec.maxCardRows).map {
      ExternalPluginMessage.CardRow(label: "R\($0)", value: "V")
    }
    let badRows = try ExternalPluginWireCodec.encodePluginMessage(
      .setExpandedCard(.init(title: "Too Many Rows", rows: tooManyRows)))
    do {
      _ = try ExternalPluginWireCodec.decodePluginMessage(fromLine: badRows)
      Issue.record("Expected oversized rows to be rejected")
    } catch .invalidPayload(let detail) {
      #expect(detail.contains("rows"))
    }

    // Oversized actions rejected.
    let tooManyActions = (0...ExternalPluginWireCodec.maxCardActions).map {
      ExternalPluginMessage.CardAction(title: "A\($0)", commandKey: "cmd\($0)")
    }
    let badActions = try ExternalPluginWireCodec.encodePluginMessage(
      .setExpandedCard(.init(title: "Too Many Actions", actions: tooManyActions)))
    do {
      _ = try ExternalPluginWireCodec.decodePluginMessage(fromLine: badActions)
      Issue.record("Expected oversized actions to be rejected")
    } catch .invalidPayload(let detail) {
      #expect(detail.contains("actions"))
    }

    // Oversized settings fields rejected.
    let tooManyFields = (0...ExternalPluginWireCodec.maxSettingsFields).map {
      ExternalPluginMessage.SettingFieldPayload(
        key: "k\($0)", title: "Field \($0)", kind: .toggle(defaultValue: false))
    }
    let badFields = try ExternalPluginWireCodec.encodePluginMessage(
      .registerSettings(tooManyFields))
    do {
      _ = try ExternalPluginWireCodec.decodePluginMessage(fromLine: badFields)
      Issue.record("Expected oversized fields to be rejected")
    } catch .invalidPayload(let detail) {
      #expect(detail.contains("fields"))
    }

    // Duplicate setting keys rejected.
    let duplicateFields = try ExternalPluginWireCodec.encodePluginMessage(
      .registerSettings([
        .init(key: "same", title: "One", kind: .toggle(defaultValue: true)),
        .init(key: "same", title: "Two", kind: .toggle(defaultValue: false)),
      ]))
    do {
      _ = try ExternalPluginWireCodec.decodePluginMessage(fromLine: duplicateFields)
      Issue.record("Expected duplicate setting key to be rejected")
    } catch .invalidPayload(let detail) {
      #expect(detail.contains("Duplicate"))
    }

    // Choice default not in options rejected.
    let invalidChoice = try ExternalPluginWireCodec.encodePluginMessage(
      .registerSettings([
        .init(
          key: "mode",
          title: "Mode",
          kind: .choice(options: ["A", "B"], defaultValue: "C")
        )
      ]))
    do {
      _ = try ExternalPluginWireCodec.decodePluginMessage(fromLine: invalidChoice)
      Issue.record("Expected invalid choice default to be rejected")
    } catch .invalidPayload(let detail) {
      #expect(detail.contains("not in options"))
    }

    // updateSetting rejects invalid/empty key.
    do {
      _ = try ExternalPluginWireCodec.decodeHostMessage(
        fromLine: Data(#"{"type":"updateSetting","key":"   ","value":true}"#.utf8))
      Issue.record("Expected empty updateSetting key to be rejected")
    } catch .invalidPayload {
      // expected
    }
    do {
      _ = try ExternalPluginWireCodec.encodeHostMessage(
        .updateSetting(key: "", value: .bool(true)))
      Issue.record("Expected empty updateSetting key to be rejected on encode")
    } catch .invalidPayload {
      // expected
    }

    // `updateSetting` encodes JSON bool, number, and string cleanly (not confused across types).
    let boolLine = try ExternalPluginWireCodec.encodeHostMessage(
      .updateSetting(key: "flag", value: .bool(false)))
    let numLine = try ExternalPluginWireCodec.encodeHostMessage(
      .updateSetting(key: "count", value: .number(1)))
    #expect(String(decoding: boolLine, as: UTF8.self).contains(#""value":false"#))
    #expect(String(decoding: numLine, as: UTF8.self).contains(#""value":1"#))
    #expect(
      try ExternalPluginWireCodec.decodeHostMessage(fromLine: boolLine)
        == .updateSetting(key: "flag", value: .bool(false)))
    #expect(
      try ExternalPluginWireCodec.decodeHostMessage(fromLine: numLine)
        == .updateSetting(key: "count", value: .number(1)))
  }
}
