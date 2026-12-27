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
}
