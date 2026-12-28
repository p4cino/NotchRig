import Foundation
import Testing

@testable import PluginSlack

struct SlackTextTests {
  @Test func controlAndFormatCharactersAreRemoved() {
    // ESC, NUL, bidi override and isolate, zero-width space, BOM, a Unicode tag character.
    let hostile = "a\u{1B}[31mb\u{0}c\u{202E}d\u{2066}e\u{200B}f\u{FEFF}g\u{E0041}h"
    #expect(SlackText.preview(hostile) == "a[31mbcdefgh")
    for scalar in SlackText.preview(hostile).unicodeScalars {
      #expect(scalar.properties.generalCategory != .control)
      #expect(scalar.properties.generalCategory != .format)
    }
  }

  @Test func lineBreaksAndSeparatorsBecomeOneSpace() {
    #expect(
      SlackText.preview("one\ntwo\r\nthree\t\tfour\u{2028}five\u{2029}six")
        == "one two three four five six")
    #expect(SlackText.preview("  spaced   out  ") == "spaced out")
  }

  @Test func theJoinerSurvivesInMessagesButNotInLabels() {
    let family = "👨\u{200D}👩\u{200D}👧"
    #expect(SlackText.preview(family) == family)
    #expect(SlackText.label(family) == "👨👩👧")
  }

  @Test func theJoinerIsKeptOnlyInsideAnEmojiSequence() {
    let heart = "❤\u{FE0F}\u{200D}🔥"
    #expect(SlackText.preview(heart) == heart)
    #expect(SlackText.preview("a\u{200D}b") == "ab")
    #expect(SlackText.preview("a\u{200D}🔥") == "a🔥")
    #expect(SlackText.preview("🔥\u{200D}b") == "🔥b")
    #expect(SlackText.preview("\u{200D}🔥") == "🔥")
    #expect(SlackText.preview("🔥\u{200D}") == "🔥")
    #expect(SlackText.preview("1\u{200D}2") == "12", "digits are not emoji here")
  }

  @Test func aCharacterBuiltFromThousandsOfCombiningMarksIsNotShown() {
    let zalgo = "a" + String(repeating: "\u{0300}", count: 5_000)
    let preview = SlackText.preview("ok " + zalgo + " end")
    #expect(preview.unicodeScalars.count <= SlackText.previewLimit * 4 + 1)
    #expect(preview.hasPrefix("ok"))
    #expect(SlackText.label(zalgo, limit: 20).unicodeScalars.count <= 81)
    // One character with a few dozen marks is cut as well, so it cannot grow tall.
    let tall = "a" + String(repeating: "\u{0300}", count: 40)
    #expect(SlackText.preview("x " + tall + " y") == "x…")
    // The longest real emoji sequences and ordinary accents are untouched.
    let kiss = "👩🏽\u{200D}❤\u{FE0F}\u{200D}💋\u{200D}👨🏿"
    #expect(SlackText.preview("go " + kiss) == "go " + kiss)
    #expect(SlackText.preview("café żółć") == "café żółć")
  }

  @Test func aMessageIsCutAfterOneHundredTwentyCharacters() {
    let text = String(repeating: "x", count: 300)
    let preview = SlackText.preview(text)
    #expect(preview == String(repeating: "x", count: 120) + "…")
    #expect(SlackText.preview(String(repeating: "y", count: 120)).count == 120)
  }

  @Test func aHugeMessageIsNotProcessedInFull() {
    let text = String(repeating: "a ", count: 1_000_000)
    #expect(SlackText.preview(text).count <= 121)
  }

  @Test func slackMarkupBecomesPlainText() {
    #expect(SlackText.preview("hi <@U123> and <@U9|bob>") == "hi @user and @bob")
    #expect(SlackText.preview("see <#C1|general> and <#C2>") == "see #general and #channel")
    #expect(SlackText.preview("<!here> <!channel> <!everyone>") == "@here @channel @everyone")
    #expect(SlackText.preview("<!subteam^S1|@devs> go") == "@devs go")
    #expect(SlackText.preview("read <https://example.com/a?b=1|the docs>") == "read the docs")
    #expect(SlackText.preview("<https://example.com/path>") == "https://example.com/path")
    #expect(SlackText.preview("a &lt;b&gt; &amp;amp; c") == "a <b> &amp; c")
  }

  @Test func markdownAndHTMLAreLeftAsTextNotRendered() {
    let text = "**bold** [link](https://evil.example) <b>x</b> `code`"
    let preview = SlackText.preview(text)
    #expect(preview.contains("**bold**"))
    #expect(preview.contains("[link](https://evil.example)"))
    #expect(preview.contains("`code`"))
  }

  @Test func relativeTime() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    func text(_ ago: Double) -> String {
      SlackText.relativeTime(from: now.addingTimeInterval(-ago), now: now)
    }
    #expect(text(0) == "now")
    #expect(text(59) == "now")
    #expect(text(60) == "1 min")
    #expect(text(3_599) == "59 min")
    #expect(text(3_600) == "1 h")
    #expect(text(86_399) == "23 h")
    #expect(text(86_400) == "1 d")
    #expect(text(6 * 86_400) == "6 d")
    #expect(text(7 * 86_400) == "1 w")
    #expect(text(-500) == "now")
  }

  @Test func onlySlackLinksAreKept() {
    #expect(SlackText.permalink("https://acme.slack.com/archives/C1/p1") != nil)
    #expect(SlackText.permalink("https://slack.com/archives/C1/p1") != nil)
    #expect(SlackText.permalink("http://acme.slack.com/archives/C1/p1") == nil)
    #expect(SlackText.permalink("https://evil.example/archives") == nil)
    #expect(SlackText.permalink("https://acme.slack.com.evil.example/x") == nil)
    #expect(SlackText.permalink("https://notslack.com/x") == nil)
    #expect(SlackText.permalink("https://user:pw@acme.slack.com/x") == nil)
    #expect(SlackText.permalink("https://acme.slack.com:8443/x") == nil)
    #expect(SlackText.permalink("https://evil.com%5C.slack.com/x") == nil)
    #expect(SlackText.permalink("https://evil.com%2Eslack.com/x") == nil)
    #expect(SlackText.permalink("https://ex\u{E4}mple.slack.com/x") == nil)
    #expect(SlackText.permalink("https://a_b.slack.com/x") == nil)
    #expect(
      SlackText.permalink("https://acme.slack.com/archives/C1/p1?thread_ts=1.2&cid=C1") != nil)
    #expect(SlackText.permalink("javascript:alert(1)") == nil)
    #expect(SlackText.permalink("slack://channel?id=C1") == nil)
    #expect(SlackText.permalink(nil) == nil)
    #expect(
      SlackText.permalink("https://acme.slack.com/" + String(repeating: "a", count: 600)) == nil)
  }
}

struct SlackModelsTests {
  @Test func emojiShortcodes() {
    #expect(SlackStatus.normalizedEmoji("") == "")
    #expect(SlackStatus.normalizedEmoji(":palm_tree:") == ":palm_tree:")
    #expect(SlackStatus.normalizedEmoji("palm_tree") == ":palm_tree:")
    #expect(SlackStatus.normalizedEmoji("+1") == ":+1:")
    #expect(SlackStatus.normalizedEmoji(":no way:") == nil)
    #expect(SlackStatus.normalizedEmoji("🌴") == nil)
    #expect(SlackStatus.normalizedEmoji("::") == nil)
    #expect(SlackStatus.normalizedEmoji(":" + String(repeating: "a", count: 101) + ":") == nil)
  }

  @Test func aStatusIsCleanedAndBounded() throws {
    let status = try #require(
      SlackStatus(text: "In a\u{202E} meeting\n", emoji: "headphones", expiresAt: nil))
    #expect(status.text == "In a meeting")
    #expect(status.emoji == ":headphones:")
    #expect(SlackStatus(text: String(repeating: "x", count: 101), emoji: "", expiresAt: nil) == nil)
    #expect(SlackStatus(text: String(repeating: "x", count: 100), emoji: "", expiresAt: nil) != nil)
    #expect(SlackStatus(text: "ok", emoji: "not an emoji", expiresAt: nil) == nil)
    #expect(SlackStatus.cleared.isClear)
  }

  @Test func aPresetComputesItsExpiryFromNow() throws {
    let now = Date(timeIntervalSince1970: 1_000)
    let preset = SlackStatusPreset(
      name: "Lunch", text: "Lunch", emoji: ":hamburger:", durationMinutes: 45)
    #expect(try #require(preset.status(now: now)).expiresAt == now.addingTimeInterval(45 * 60))
    let open = SlackStatusPreset(name: "Away", text: "Away", emoji: "", durationMinutes: nil)
    #expect(try #require(open.status(now: now)).expiresAt == nil)
  }

  @Test func aHugeOrNegativeDurationTypedInSettingsNeverTrapsOrSendsThePast() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var preset = SlackStatusPreset(name: "x", text: "x", emoji: "")
    for minutes in [Int.max, 99_999_999_999_999, 0, -5, Int.min] {
      preset.durationMinutes = minutes
      let expiry = try #require(preset.status(now: now)?.expiresAt)
      #expect(expiry >= now.addingTimeInterval(60))
      #expect(expiry <= now.addingTimeInterval(1_440 * 60))
    }
    #expect(SlackWebAPI.unixSeconds(Date(timeIntervalSince1970: 1e300)) == 4_102_444_800)
    #expect(SlackWebAPI.unixSeconds(Date(timeIntervalSince1970: -1e300)) == 0)
    #expect(SlackWebAPI.unixSeconds(Date(timeIntervalSince1970: .nan)) == 0)
    #expect(SlackWebAPI.unixSeconds(Date(timeIntervalSince1970: 1_800_000_000.9)) == 1_800_000_000)
  }

  @Test func presetValuesAreClamped() {
    #expect(
      SlackStatusPreset(name: "x", text: "", emoji: "", durationMinutes: 0).durationMinutes == 1)
    #expect(
      SlackStatusPreset(name: "x", text: "", emoji: "", durationMinutes: 99_999).durationMinutes
        == 1_440)
    #expect(
      SlackStatusPreset(name: String(repeating: "n", count: 100), text: "", emoji: "").name.count
        <= 31)
  }

  @Test func configurationSurvivesJSONAndOldData() throws {
    var configuration = SlackConfiguration()
    configuration.hasToken = true
    configuration.mentionAlertsEnabled = true
    let data = try JSONEncoder().encode(configuration)
    #expect(try JSONDecoder().decode(SlackConfiguration.self, from: data) == configuration)

    let empty = try JSONDecoder().decode(SlackConfiguration.self, from: Data("{}".utf8))
    #expect(!empty.hasToken)
    #expect(!empty.mentionAlertsEnabled)
    #expect(empty.presets == SlackStatusPreset.defaults)
  }

  @Test func theNumberOfPresetsIsCapped() {
    var configuration = SlackConfiguration()
    configuration.presets = []
    for index in 0..<30 {
      configuration.presets.append(SlackStatusPreset(name: "p\(index)", text: "t", emoji: ""))
    }
    #expect(configuration.presets.count == SlackConfiguration.maximumPresets)
  }

  @Test func tokenChecks() {
    #expect(SlackToken.problem(with: slackToken) == nil)
    #expect(SlackToken.problem(with: "") != nil)
    #expect(SlackToken.problem(with: "xoxb-1234567890-abcdefghij")?.contains("bot") == true)
    #expect(SlackToken.problem(with: "xapp-1-A0123456789-abcdef")?.contains("app-level") == true)
    #expect(SlackToken.problem(with: "hunter2hunter2hunter2hunter2") != nil)
    #expect(SlackToken.problem(with: "xoxp-short") != nil)
    #expect(SlackToken.problem(with: "Authorization: Bearer xoxp-1234567890-abcdefghij") != nil)
    #expect(SlackToken.problem(with: "xoxp-1234567890-abc\u{0}defghij") != nil)
    #expect(SlackToken.problem(with: "xoxp-" + String(repeating: "a", count: 400)) != nil)
    // A message about a rejected token never repeats it.
    for bad in ["xoxb-1234567890-SECRETSECRET", "xoxp-SECRET SECRET SECRET"] {
      #expect(SlackToken.problem(with: bad)?.contains("SECRET") == false)
    }
  }
}
