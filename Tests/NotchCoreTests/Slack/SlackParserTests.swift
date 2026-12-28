import Foundation
import Testing

@testable import PluginSlack

private let searchFixture = """
  {
    "ok": true,
    "query": "to:me",
    "messages": {
      "total": 5,
      "matches": [
        {
          "type": "message", "user": "U2", "username": "alice", "ts": "1700000300.000200",
          "text": "Hey <@U1>, can you look at <#C1|general>?\\n\\u202Eevil",
          "channel": {"id": "C1", "name": "general", "is_im": false, "is_mpim": false},
          "permalink": "https://acme.slack.com/archives/C1/p1700000300000200"
        },
        {
          "type": "message", "user": "U3", "username": "bob", "ts": "1700000500.000100",
          "text": "ping",
          "channel": {"id": "D1", "name": "U3", "is_im": true, "is_mpim": false},
          "permalink": "https://evil.example/archives/D1/p1"
        },
        {
          "type": "message", "user": "U4", "username": "carol", "ts": "1700000100.000100",
          "text": "group",
          "channel": {"id": "G1", "name": "mpdm-a--b--c-1", "is_im": false, "is_mpim": true}
        },
        {"type": "message", "user": "U5", "text": "no ts", "channel": {"id": "C9", "name": "x"}},
        {"type": "message", "user": "U5", "ts": "1700000700.0", "text": "no channel"},
        {"type": "message", "user": "u lower", "ts": "oops", "text": "bad ts",
         "channel": {"id": "C9", "name": "x"}}
      ]
    }
  }
  """

struct SlackParserTests {
  @Test func searchMatchesBecomeSanitizedMentionsNewestFirst() throws {
    let mentions = try SlackResponseParser.mentions(from: Data(searchFixture.utf8))
    #expect(
      mentions.map(\.id) == [
        "D1:1700000500.000100", "C1:1700000300.000200", "G1:1700000100.000100",
      ])

    let channel = try #require(mentions.first { $0.kind == .channel })
    #expect(channel.location == "#general")
    #expect(channel.authorID == "U2")
    #expect(channel.authorHandle == "alice")
    #expect(channel.preview == "Hey @user, can you look at #general? evil")
    #expect(channel.permalink?.host == "acme.slack.com")
    #expect(channel.timestamp == 1_700_000_300.0002)

    let direct = try #require(mentions.first { $0.kind == .directMessage })
    #expect(direct.location == "Direct message")
    #expect(direct.channelName.isEmpty)
    #expect(direct.permalink == nil, "an address outside Slack is dropped")

    let group = try #require(mentions.first { $0.kind == .groupMessage })
    #expect(group.location == "Group message")
    #expect(group.permalink == nil)
  }

  @Test func anEmptyOrMissingMessagesObjectIsNoMentions() throws {
    #expect(try SlackResponseParser.mentions(from: Data(#"{"ok":true}"#.utf8)).isEmpty)
    #expect(
      try SlackResponseParser.mentions(from: Data(#"{"ok":true,"messages":{"matches":[]}}"#.utf8))
        .isEmpty)
  }

  @Test func garbageIsUnreadableNotACrash() {
    for text in ["", "not json", "[]", #"{"ok":true,"messages":"x"}"#] {
      #expect(throws: SlackError.unreadableResponse) {
        try SlackResponseParser.mentions(from: Data(text.utf8))
      }
    }
  }

  @Test func resultsAreCappedAndMergedWithoutDuplicates() {
    let first = (0..<30).map { slackMention($0, at: Double($0 + 100)) }
    let second = [slackMention(5, at: 105), slackMention(99, at: 1_000)]
    let merged = SlackResponseParser.merged([first, second])
    #expect(merged.count == 31)
    #expect(merged.first?.id == "C1:99")
    #expect(Set(merged.map(\.id)).count == merged.count)
  }

  @Test func theMatchesProcessedAreBounded() throws {
    let match = #"{"user":"U2","ts":"1700000000.0001","text":"x","channel":{"id":"C1"}}"#
    let body =
      #"{"ok":true,"messages":{"matches":["#
      + Array(repeating: match, count: 500).joined(separator: ",") + "]}}"
    #expect(
      try SlackResponseParser.mentions(from: Data(body.utf8)).count
        <= SlackResponseParser.maximumMatches)
  }

  @Test func identity() throws {
    let data = Data(
      #"{"ok":true,"user_id":"U1","user":"me\u202E","team":"Acme\u0000 Inc","url":"https://acme.slack.com/"}"#
        .utf8)
    let identity = try SlackResponseParser.identity(from: data)
    #expect(identity.userID == "U1")
    #expect(identity.userName == "me")
    #expect(identity.teamName == "Acme Inc")
    for text in [#"{"ok":true}"#, #"{"ok":true,"user_id":"not an id"}"#, "{}"] {
      #expect(throws: SlackError.unreadableResponse) {
        try SlackResponseParser.identity(from: Data(text.utf8))
      }
    }
  }

  @Test func displayNamePrefersDisplayThenRealThenHandle() throws {
    func name(_ json: String) throws -> String {
      try SlackResponseParser.displayName(from: Data(json.utf8))
    }
    #expect(
      try name(
        #"{"ok":true,"user":{"name":"al","real_name":"Alice R","profile":{"display_name":"Ali","real_name":"Alice Rea"}}}"#
      ) == "Ali")
    #expect(
      try name(
        #"{"ok":true,"user":{"name":"al","real_name":"Alice R","profile":{"display_name":"","real_name":"Alice Rea"}}}"#
      ) == "Alice Rea")
    #expect(
      try name(#"{"ok":true,"user":{"name":"al","real_name":"Alice R","profile":{}}}"#) == "Alice R"
    )
    #expect(try name(#"{"ok":true,"user":{"name":"al"}}"#) == "al")
    #expect(
      try name(#"{"ok":true,"user":{"name":"al","profile":{"display_name":"A\u202ELI"}}}"#) == "ALI"
    )
    #expect(throws: SlackError.unreadableResponse) { try name(#"{"ok":true,"user":{}}"#) }
  }

  @Test func slackErrorCodesMapToKinds() {
    #expect(SlackError.from(code: "invalid_auth") == .unauthorized)
    #expect(SlackError.from(code: "token_revoked") == .unauthorized)
    #expect(SlackError.from(code: "account_inactive") == .unauthorized)
    #expect(SlackError.from(code: "missing_scope") == .missingScope)
    #expect(SlackError.from(code: "not_allowed_token_type") == .forbidden)
    #expect(SlackError.from(code: "ratelimited") == .rateLimited(until: nil))
    #expect(SlackError.from(code: "user_not_found") == .api(code: "user_not_found"))
  }

  @Test func anErrorCodeThatIsNotAPlainCodeIsNeverShown() {
    for hostile in [
      "xoxp-1234567890-SECRET", "Has Spaces", "UPPER", "a\u{202E}b", "",
      String(repeating: "a", count: 41),
    ] {
      #expect(SlackError.from(code: hostile) == .api(code: "unknown"), "\(hostile)")
    }
  }

  @Test func envelope() throws {
    try SlackResponseParser.checkEnvelope(Data(#"{"ok":true}"#.utf8))
    #expect(throws: SlackError.unauthorized) {
      try SlackResponseParser.checkEnvelope(Data(#"{"ok":false,"error":"invalid_auth"}"#.utf8))
    }
    #expect(throws: SlackError.api(code: "unknown")) {
      try SlackResponseParser.checkEnvelope(Data(#"{"ok":false}"#.utf8))
    }
    #expect(throws: SlackError.unreadableResponse) {
      try SlackResponseParser.checkEnvelope(Data("<html>".utf8))
    }
  }

  @Test func identifiers() {
    #expect(SlackResponseParser.identifier("U024BE7LH") == "U024BE7LH")
    #expect(SlackResponseParser.identifier("") == nil)
    #expect(SlackResponseParser.identifier("u1") == nil)
    #expect(SlackResponseParser.identifier("U1&x=1") == nil)
    #expect(SlackResponseParser.identifier(String(repeating: "A", count: 33)) == nil)
  }
}
