import Foundation

/// Reads Slack's JSON. Pure, so it is tested with fixtures. Every string that came from Slack is
/// sanitized here, so nothing downstream sees raw text.
enum SlackResponseParser {
  /// Messages kept per search.
  static let maximumMatches = 20

  private struct Envelope: Decodable {
    let ok: Bool
    let error: String?
  }

  /// Throws the `SlackError` for a response with `ok: false`.
  static func checkEnvelope(_ data: Data) throws {
    guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else {
      throw SlackError.unreadableResponse
    }
    guard envelope.ok else { throw SlackError.from(code: envelope.error ?? "") }
  }

  // MARK: auth.test

  private struct AuthTest: Decodable {
    let userId: String?
    let user: String?
    let team: String?

    enum CodingKeys: String, CodingKey {
      case userId = "user_id"
      case user, team
    }
  }

  static func identity(from data: Data) throws -> SlackIdentity {
    guard let response = try? JSONDecoder().decode(AuthTest.self, from: data),
      let userID = response.userId.flatMap(identifier)
    else { throw SlackError.unreadableResponse }
    return SlackIdentity(
      userID: userID, userName: SlackText.label(response.user ?? ""),
      teamName: SlackText.label(response.team ?? ""))
  }

  // MARK: search.messages

  private struct Search: Decodable {
    struct Messages: Decodable {
      let matches: [Match]?
    }
    struct Match: Decodable {
      struct Channel: Decodable {
        let id: String?
        let name: String?
        let isIm: Bool?
        let isMpim: Bool?

        enum CodingKeys: String, CodingKey {
          case id, name
          case isIm = "is_im"
          case isMpim = "is_mpim"
        }
      }
      let user: String?
      let username: String?
      let ts: String?
      let text: String?
      let permalink: String?
      let channel: Channel?
    }
    let messages: Messages?
  }

  /// The matches of a `search.messages` answer, newest first. A match without a channel or a
  /// timestamp is skipped rather than failing the whole answer.
  static func mentions(from data: Data) throws -> [SlackMention] {
    guard let response = try? JSONDecoder().decode(Search.self, from: data) else {
      throw SlackError.unreadableResponse
    }
    let matches = (response.messages?.matches ?? []).prefix(maximumMatches * 2)
    let parsed = matches.compactMap { match -> SlackMention? in
      guard let channelID = match.channel?.id.flatMap(identifier),
        let ts = match.ts, let timestamp = Double(ts), timestamp.isFinite, timestamp > 0
      else { return nil }
      let kind: SlackMention.Kind =
        match.channel?.isIm == true
        ? .directMessage : match.channel?.isMpim == true ? .groupMessage : .channel
      return SlackMention(
        id: channelID + ":" + SlackText.label(ts, limit: 32),
        kind: kind,
        channelName: kind == .channel ? SlackText.label(match.channel?.name ?? "") : "",
        authorID: match.user.flatMap(identifier) ?? "",
        authorHandle: SlackText.label(match.username ?? "", limit: 40),
        preview: SlackText.preview(match.text ?? ""),
        timestamp: timestamp,
        permalink: SlackText.permalink(match.permalink))
    }
    return Array(merged([parsed]).prefix(maximumMatches))
  }

  /// Combines the results of several searches: no duplicates, newest first.
  static func merged(_ lists: [[SlackMention]]) -> [SlackMention] {
    var seen = Set<String>()
    return lists.joined()
      .filter { seen.insert($0.id).inserted }
      .sorted { $0.timestamp > $1.timestamp }
  }

  // MARK: users.info

  private struct UserInfo: Decodable {
    struct User: Decodable {
      struct Profile: Decodable {
        let displayName: String?
        let realName: String?

        enum CodingKeys: String, CodingKey {
          case displayName = "display_name"
          case realName = "real_name"
        }
      }
      let name: String?
      let realName: String?
      let profile: Profile?

      enum CodingKeys: String, CodingKey {
        case name, profile
        case realName = "real_name"
      }
    }
    let user: User?
  }

  /// The name people see: display name, then real name, then handle.
  static func displayName(from data: Data) throws -> String {
    guard let user = (try? JSONDecoder().decode(UserInfo.self, from: data))?.user else {
      throw SlackError.unreadableResponse
    }
    let candidates = [user.profile?.displayName, user.profile?.realName, user.realName, user.name]
    for candidate in candidates {
      let name = SlackText.label(candidate ?? "", limit: 40)
      if !name.isEmpty { return name }
    }
    throw SlackError.unreadableResponse
  }

  /// Slack IDs are short upper-case alphanumerics. Anything else is not an ID.
  static func identifier(_ raw: String) -> String? {
    guard (1...32).contains(raw.utf8.count),
      raw.utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) })
    else { return nil }
    return raw
  }
}
