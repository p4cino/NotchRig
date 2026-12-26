import Foundation

enum MeetingProvider: String, CaseIterable, Hashable, Sendable {
  case googleMeet
  case zoom
  case microsoftTeams
  case webex
  case whereby
  case jitsi

  var displayName: String {
    switch self {
    case .googleMeet: "Google Meet"
    case .zoom: "Zoom"
    case .microsoftTeams: "Microsoft Teams"
    case .webex: "Webex"
    case .whereby: "Whereby"
    case .jitsi: "Jitsi"
    }
  }
}

/// A join link that is safe to open: `https`, on a known provider's host, pointing at a meeting.
///
/// Event data comes from anyone who can send an invitation, so this type can only be created by
/// validating a URL.
struct MeetingLink: Hashable, Sendable {
  private static let webPorts: Set<Int?> = [nil, 443]

  let provider: MeetingProvider
  let url: URL

  /// Returns the lowercase host if `candidate` is a plain `http`/`https` URL without credentials,
  /// a non-standard port, or malformed DNS labels.
  static func webHost(of candidate: URLComponents) -> String? {
    guard
      let scheme = candidate.scheme?.lowercased(), ["https", "http"].contains(scheme),
      candidate.user == nil, candidate.password == nil,
      webPorts.contains(candidate.port),
      let host = candidate.encodedHost?.lowercased(),
      isValidHost(host)
    else { return nil }
    return host
  }

  /// Returns `nil` unless `candidate` leads to a meeting. Plain `http` is upgraded to `https`; every
  /// other scheme is refused.
  init?(_ candidate: URLComponents) {
    guard
      let host = Self.webHost(of: candidate),
      let segments = Self.safePathSegments(of: candidate),
      let provider = MeetingProvider(host: host, segments: segments)
    else { return nil }

    var secure = candidate
    secure.scheme = "https"
    guard let url = secure.url else { return nil }
    self.provider = provider
    self.url = url
  }

  private static func isValidHost(_ host: String) -> Bool {
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    return labels.count >= 2
      && labels.allSatisfy { label in
        guard let first = label.first, let last = label.last, first != "-", last != "-" else {
          return false
        }
        return label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
      }
  }

  /// Returns lowercase decoded path segments, or `nil` if the path contains traversal segments or
  /// backslashes, whether raw or percent-encoded.
  private static func safePathSegments(of candidate: URLComponents) -> [String]? {
    let raw = candidate.percentEncodedPath.lowercased()
    let decoded = candidate.path.lowercased()
    guard !raw.contains("%5c"), !decoded.contains("\\") else { return nil }
    let rawSegments = raw.split(separator: "/").map(String.init)
    let decodedSegments = decoded.split(separator: "/").map(String.init)
    guard
      !rawSegments.contains(where: { $0 == "." || $0 == ".." }),
      !decodedSegments.contains(where: { $0 == "." || $0 == ".." })
    else { return nil }
    return decodedSegments
  }
}

extension MeetingProvider {
  /// Pages on Whereby and Jitsi hosts that share the shape of a room address.
  private static let reservedRoomNames: Set<String> = [
    "about", "blog", "information", "login", "org", "pricing", "signup", "static", "user",
  ]
  private static let wherebyServiceHosts: Set<String> = [
    "api.whereby.com", "docs.whereby.com", "help.whereby.com", "status.whereby.com",
  ]
  private static let teamsHosts: Set<String> = [
    "teams.microsoft.com", "teams.live.com", "teams.cloud.microsoft",
    "gov.teams.microsoft.us", "dod.teams.microsoft.us",
  ]

  /// Recognizes a meeting by host *and* path, because invitations also link to dial-in numbers,
  /// recordings and help pages of the same provider.
  fileprivate init?(host: String, segments: [String]) {
    guard let first = segments.first else { return nil }

    switch host {
    case "meet.google.com" where Self.isGoogleMeet(segments):
      self = .googleMeet
    case _ where Self.isHost(host, in: ["zoom.us", "zoom.com", "zoomgov.com"]):
      guard Self.isZoomMeeting(segments) else { return nil }
      self = .zoom
    case _ where Self.teamsHosts.contains(host):
      guard
        (segments.starts(with: ["l", "meetup-join"]) && segments.count > 2)
          || (first == "meet" && segments.count > 1)
      else { return nil }
      self = .microsoftTeams
    case _ where host.hasSuffix(".webex.com"):
      guard Self.isWebexMeeting(segments) else { return nil }
      self = .webex
    case _ where Self.isHost(host, in: ["whereby.com"]):
      guard
        segments.count == 1, !Self.reservedRoomNames.contains(first),
        !Self.wherebyServiceHosts.contains(host)
      else { return nil }
      self = .whereby
    case "meet.jit.si", "8x8.vc":
      guard !Self.reservedRoomNames.contains(first) else { return nil }
      self = .jitsi
    default:
      return nil
    }
  }

  private static func isHost(_ host: String, in domains: [String]) -> Bool {
    domains.contains { host == $0 || host.hasSuffix(".\($0)") }
  }

  /// `/abc-defg-hij` or `/lookup/<nickname>`.
  private static func isGoogleMeet(_ segments: [String]) -> Bool {
    if segments.first == "lookup" { return segments.count == 2 }
    guard segments.count == 1 else { return false }
    let groups = segments[0].split(separator: "-", omittingEmptySubsequences: false)
    return groups.map(\.count) == [3, 4, 3]
      && groups.joined().allSatisfy { $0.isASCII && $0.isLetter }
  }

  /// `/j/<id>`, `/w/<id>`, `/s/<id>`, `/my/<name>`, `/wc/join/<id>` or `/wc/<id>/join`.
  private static func isZoomMeeting(_ segments: [String]) -> Bool {
    guard segments.count >= 2 else { return false }
    switch segments[0] {
    case "j", "w", "s": return segments.count == 2 && isNumber(segments[1])
    case "my": return segments.count == 2
    case "wc":
      return segments.count == 3
        && (segments[1] == "join" && isNumber(segments[2])
          || segments[2] == "join" && isNumber(segments[1]))
    default: return false
    }
  }

  /// `/meet/<name>`, `/join/<name>`, `/<site>/j.php`, `/wbxmjs/joinservice/…` or
  /// `/webappng/sites/<site>/meeting/…`.
  private static func isWebexMeeting(_ segments: [String]) -> Bool {
    guard segments.count >= 2 else { return false }
    switch segments[0] {
    case "meet", "join": return segments.count == 2
    case "wbxmjs": return segments.count > 2 && segments[1] == "joinservice"
    case "webappng": return segments.count > 4 && segments[1] == "sites" && segments[3] == "meeting"
    default: return segments.last == "j.php"
    }
  }

  private static func isNumber(_ text: String) -> Bool {
    !text.isEmpty && text.allSatisfy { $0.isASCII && $0.isNumber }
  }
}
