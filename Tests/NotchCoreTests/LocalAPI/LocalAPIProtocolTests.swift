import Foundation
import NotchPluginSDK
import Testing

@testable import PluginLocalAPI

@Suite("LocalAPIProtocol")
struct LocalAPIProtocolTests {
  @Test func roundTripsAllRequestKinds() throws {
    let requests: [LocalAPIRequest] = [
      .ping,
      .list,
      .clear,
      .end(key: "build-1"),
      .publish(
        LocalPublishRequest(
          key: "deploy.prod",
          title: "Deploying API",
          systemImage: "arrow.up.circle.fill",
          kind: .text,
          text: "Step 2/3",
          priority: .ambient,
          ttlSeconds: 60
        )
      ),
      .publish(
        LocalPublishRequest(
          key: "build_2",
          title: "Compiling",
          systemImage: "hammer.fill",
          kind: .progress,
          value: 0.42,
          priority: .standard,
          ttlSeconds: 120
        )
      ),
      .publish(
        LocalPublishRequest(
          key: "timer-1",
          title: "Cooldown",
          kind: .countdown,
          seconds: 90,
          priority: .timeSensitive,
          ttlSeconds: 90
        )
      ),
      .publish(
        LocalPublishRequest(
          key: "watch",
          title: "Test Watch",
          kind: .elapsed,
          seconds: 15,
          priority: .standard
        )
      ),
    ]

    for request in requests {
      let line = try request.encodeLine()
      #expect(line.last == 0x0A)
      #expect(line.count <= LocalAPIProtocol.maxLineBytes + 1)
      let decoded = try LocalAPIRequest.decodeLine(line)
      var expected = request
      if case .publish(var payload) = expected, payload.systemImage == nil {
        payload = LocalPublishRequest(
          key: payload.key,
          title: payload.title,
          systemImage: LocalAPIProtocol.defaultSystemImage,
          kind: payload.kind,
          text: payload.text,
          value: payload.value,
          seconds: payload.seconds,
          priority: payload.priority,
          ttlSeconds: payload.ttlSeconds
        )
        expected = .publish(payload)
      }
      #expect(decoded == expected)
    }
  }

  @Test func roundTripsResponsesAndSanitizesErrorMessages() throws {
    let snapshot = LocalActivitySnapshot(
      key: "build",
      title: "Build",
      systemImage: "hammer.fill",
      kind: .progress,
      value: 0.75,
      priority: .timeSensitive,
      expiresAt: Date(timeIntervalSince1970: 1_767_000_120)
    )
    let okResponse = LocalAPIResponse.ok(version: 1, activities: [snapshot])
    let decodedOK = try LocalAPIResponse.decodeLine(try okResponse.encodeLine())
    #expect(decodedOK == okResponse)

    let dirtyError = LocalAPIResponse.error("bad\u{202E}input\nline\u{0007}here")
    let decodedError = try LocalAPIResponse.decodeLine(try dirtyError.encodeLine())
    #expect(decodedError.status == .error)
    #expect(decodedError.message == "badinput linehere")
  }

  @Test func clampsCriticalPriorityNeverAboveTimeSensitive() throws {
    let raw = Data(
      """
      {"command":"publish","key":"alert","title":"Alert","kind":"text","text":"hi","priority":"critical"}
      """.utf8
    )
    let decoded = try LocalAPIRequest.decodeLine(raw)
    guard case .publish(let payload) = decoded else {
      Issue.record("Expected publish request")
      return
    }
    #expect(payload.priority == .timeSensitive)
    #expect(payload.priority?.liveActivityPriority == .timeSensitive)
    #expect(LocalActivityPriority.clamped(.critical) == .timeSensitive)
    #expect(LocalActivityPriority.clamped(.critical).liveActivityPriority <= .timeSensitive)

    let unknown = Data(
      """
      {"command":"publish","key":"alert","title":"Alert","kind":"text","text":"hi","priority":"urgent"}
      """.utf8
    )
    #expect(throws: (any Error).self) {
      _ = try LocalAPIRequest.decodeLine(unknown)
    }
  }

  @Test func stripsControlFormatBidiAndSeparatorsPreservingZWJ() {
    let raw = "  Hello\u{202E}\u{0000}\u{001B}\u{200B}\u{2028}world\u{00A0}👩\u{200D}💻\t!  "
    let clean = LocalAPIProtocol.sanitizeDisplayText(raw, maxLength: 80)
    #expect(clean == "Hello world 👩\u{200D}💻 !")
  }

  @Test func enforcesTitleAndTextLengthCaps() throws {
    let longTitle = String(repeating: "T", count: 120)
    let longText = String(repeating: "X", count: 200)
    let request = LocalAPIRequest.publish(
      LocalPublishRequest(
        key: "caps",
        title: longTitle,
        kind: .text,
        text: longText
      )
    )
    guard case .publish(let validated) = try request.validated() else {
      Issue.record("Expected publish request")
      return
    }
    #expect(validated.title.count == LocalAPIProtocol.maxTitleLength)
    #expect(validated.text?.count == LocalAPIProtocol.maxTextLength)
  }

  @Test func rejectsEmptyTitleOrTextAfterSanitization() {
    let onlyControls = "\u{202E}\u{0000}\u{200B}\u{2028}   "
    #expect(throws: LocalAPIValidationError.emptyTitle) {
      _ = try LocalPublishRequest(key: "a", title: onlyControls, kind: .elapsed).validated()
    }
    #expect(throws: LocalAPIValidationError.emptyText) {
      _ = try LocalPublishRequest(key: "a", title: "Valid", kind: .text, text: onlyControls)
        .validated()
    }
  }

  @Test func rejectsInvalidIdentifiersAndSymbols() {
    let badKeys = [
      "", "-leading-dash", ".leading-dot", "has space", "../escape", "bad/slash",
      String(repeating: "a", count: 65), "emoji😀", "key$1",
    ]
    for key in badKeys {
      #expect(throws: LocalAPIValidationError.invalidKey(key)) {
        _ = try LocalAPIRequest.end(key: key).validated()
      }
    }

    let badSymbols = [
      "", ".bad", "-bad", "two..dots", "a/b", "symbol name", "sym\u{202E}",
      String(repeating: "s", count: 65),
    ]
    for symbol in badSymbols {
      #expect(throws: LocalAPIValidationError.invalidSystemImage(symbol)) {
        _ = try LocalPublishRequest(
          key: "ok",
          title: "Title",
          systemImage: symbol,
          kind: .elapsed
        ).validated()
      }
    }
  }

  @Test func enforcesLineSizeCapAndFraming() throws {
    let prefix =
      "{\"command\":\"publish\",\"key\":\"big\",\"title\":\"T\",\"kind\":\"text\",\"text\":\""
    let suffix = "\"}"
    let paddingNeeded = LocalAPIProtocol.maxLineBytes - prefix.utf8.count - suffix.utf8.count
    let exactFrame = Data(
      (prefix + String(repeating: "a", count: paddingNeeded) + suffix + "\n").utf8)
    #expect(exactFrame.count == LocalAPIProtocol.maxLineBytes + 1)
    let exactDecoded = try LocalAPIRequest.decodeLine(exactFrame)
    guard case .publish(let payload) = exactDecoded else {
      Issue.record("Expected publish request")
      return
    }
    #expect(payload.text?.count == LocalAPIProtocol.maxTextLength)

    let oversized = Data(repeating: 0x61, count: LocalAPIProtocol.maxLineBytes + 1)
    #expect(
      throws: LocalAPIValidationError.lineTooLarge(byteCount: LocalAPIProtocol.maxLineBytes + 1)
    ) {
      _ = try LocalAPIRequest.decodeLine(oversized)
    }

    #expect(throws: LocalAPIValidationError.emptyLine) {
      _ = try LocalAPIRequest.decodeLine(Data("\n".utf8))
    }

    #expect(throws: LocalAPIValidationError.embeddedNewline) {
      _ = try LocalAPIRequest.decodeLine(
        Data("{\"command\":\"ping\"}\n{\"command\":\"ping\"}".utf8))
    }

    let crlf = Data("{\"command\":\"ping\"}\r\n".utf8)
    #expect(try LocalAPIRequest.decodeLine(crlf) == .ping)
  }

  @Test func rejectsInvalidProgressDurationAndTTL() {
    for bad in [-0.01, 1.01, .nan, .infinity] {
      #expect(throws: (any Error).self) {
        _ = try LocalPublishRequest(key: "p", title: "P", kind: .progress, value: bad).validated()
      }
    }
    for bad in [0.0, -5.0, .nan, .infinity, LocalAPIProtocol.maxCountdownSeconds + 1] {
      #expect(throws: (any Error).self) {
        _ = try LocalPublishRequest(key: "c", title: "C", kind: .countdown, seconds: bad)
          .validated()
      }
    }
    for bad in [0, -1, 86_401] {
      #expect(throws: LocalAPIValidationError.invalidTTL(bad)) {
        _ = try LocalPublishRequest(key: "t", title: "T", kind: .elapsed, ttlSeconds: bad)
          .validated()
      }
    }
  }
}
