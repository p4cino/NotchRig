import Foundation
import Testing

@testable import PluginCalendar

struct MeetingLinkParserTests {
  @Test(arguments: [
    ("https://meet.google.com/abc-defg-hij", MeetingProvider.googleMeet),
    ("https://meet.google.com/abc-defg-hij?authuser=1&hs=122", .googleMeet),
    ("https://meet.google.com/lookup/team-sync", .googleMeet),
    ("https://zoom.us/j/1234567890", .zoom),
    ("https://us02web.zoom.us/j/1234567890?pwd=QUJD.1", .zoom),
    ("https://acme.zoom.us/my/jane.doe", .zoom),
    ("https://acme.zoom.us/w/1234567890?tk=x", .zoom),
    ("https://app.zoom.us/wc/1234567890/join", .zoom),
    ("https://zoom.us/wc/join/1234567890", .zoom),
    ("https://agency.zoomgov.com/j/1234567890", .zoom),
    (
      "https://teams.microsoft.com/l/meetup-join/19%3ameeting_YWJj%40thread.v2/0?context=%7b%22Tid%22%3a%221%22%7d",
      .microsoftTeams
    ),
    ("https://teams.microsoft.com/meet/2345678901234?p=abc", .microsoftTeams),
    ("https://teams.live.com/meet/9345678901234", .microsoftTeams),
    ("https://acme.webex.com/meet/jane", .webex),
    ("https://acme.webex.com/join/jane", .webex),
    ("https://acme.webex.com/acme/j.php?MTID=m0123456789abcdef", .webex),
    ("https://acme.webex.com/wbxmjs/joinservice/sites/acme/meeting/download/abc", .webex),
    ("https://acme.webex.com/webappng/sites/acme/meeting/info/abc", .webex),
    ("https://whereby.com/jane-doe", .whereby),
    ("https://acme.whereby.com/planning?roomKey=abc", .whereby),
    ("https://meet.jit.si/TeamSync", .jitsi),
    ("https://meet.jit.si/moderated/0123abcd#config.startWithVideoMuted=true", .jitsi),
    ("https://8x8.vc/vpaas-magic-cookie-1/TeamSync", .jitsi),
  ])
  func recognizesJoinLinkInEveryField(address: String, provider: MeetingProvider) throws {
    let url = try #require(URL(string: address))
    let links = [
      MeetingLinkParser.link(url: url),
      MeetingLinkParser.link(location: address),
      MeetingLinkParser.link(notes: "Hello,\njoin here: <\(address)>.\nBye"),
      MeetingLinkParser.link(notes: "[Join](\(address))"),
      MeetingLinkParser.link(
        notes: "&lt;\(address.replacingOccurrences(of: "&", with: "&amp;"))&gt;&nbsp;<br>"),
      MeetingLinkParser.link(
        notes: "\(address.replacingOccurrences(of: "&", with: "&amp;"))&nbsp;Bye"),
      MeetingLinkParser.link(
        notes: "<a href=\"\(address.replacingOccurrences(of: "&", with: "&amp;"))\">Join</a>"),
      MeetingLinkParser.link(
        notes: "<a href=&#39;\(address.replacingOccurrences(of: "&", with: "&amp;"))&#39;>Join</a>"
      ),
      MeetingLinkParser.link(
        notes:
          "<a href=&apos;\(address.replacingOccurrences(of: "&", with: "&amp;"))"
          + "&apos;>Join</a>"
      ),
    ]
    for link in links {
      #expect(link?.provider == provider)
      #expect(link?.url.absoluteString == address)
    }
  }

  @Test(arguments: [
    // Schemes that are not the web, including ones smuggling an https URL.
    "javascript:alert(1)", "javascript://zoom.us/j/1%0aalert(1)",
    "javascript://x/https://zoom.us/j/1234567890", "javascript:https://zoom.us/j/1234567890",
    "file:///etc/passwd", "file://zoom.us/j/1234567890",
    "file:///tmp/https://zoom.us/j/1234567890", "data:text/html,zoom.us",
    "ftp://zoom.us/j/1234567890", "ftp://evil.com/https://zoom.us/j/1234567890",
    "zoommtg://zoom.us/join?confno=1", "zoommtg://zoom.us/join?url=https://zoom.us/j/1234567890",
    "x-apple.systempreferences:com.apple.preference.security",
    // Hosts that only look like a provider's, or have malformed DNS labels.
    "https://zoom.us.evil.com/j/1234567890", "https://evilzoom.us/j/1234567890",
    "https://zoom.us@evil.com/j/1234567890", "https://evil.com/zoom.us/j/1234567890",
    "https://evil.com/?u=https://zoom.us/j/1234567890",
    "http://evil.com/?u=https://zoom.us/j/1234567890",
    "evil.com/?u=https://zoom.us/j/1234567890", "//https://zoom.us/j/1234567890",
    "https://zооm.us/j/1234567890", "https://.zoom.us/j/1234567890",
    "https://a..zoom.us/j/1234567890", "https://%7a%6f%6f%6d.us/j/1234567890",
    "https://webex.com.evil.com/meet/jane", "https://.webex.com/meet/jane",
    "https://.whereby.com/room", "https://meet.google.com.evil.com/abc-defg-hij",
    // Credentials and ports have no place in a join link.
    "https://user:secret@zoom.us/j/1234567890", "https://zoom.us:8443/j/1234567890",
    // Path traversal and percent-encoding evasion.
    "https://zoom.us/j/1234567890/../../rec/share/abc",
    "https://zoom.us/j/1234567890/%2e%2e/%2e%2e/rec/share/abc",
    "https://zoom.us/j/1234567890/extra", "https://zoom.us/my/../account",
    "https://zoom.us/my/foo%5c..%5cevil",
    "https://teams.microsoft.com/meet/../../anything",
    "https://teams.microsoft.com/l/meetup-join/../../anything",
    "https://acme.webex.com/meet/../../anything",
    "https://meet.google.com/lookup/..",
    "https://whereby.com/..", "https://whereby.com/.", "https://whereby.com/%2e%2e",
    "https://whereby.com/%6c%6f%67%69%6e", "https://whereby.com/foo%2fbar",
    "https://whereby.com/foo%2f..%2flogin",
    "https://meet.jit.si/room/../../static/evil",
    "https://meet.jit.si/%73%74%61%74%69%63/dialInInfo.html",
    // Other or incomplete pages of the providers.
    "https://meet.google.com", "https://meet.google.com/landing", "https://zoom.us/rec/share/abc",
    "https://zoom.us/meeting/register/abc", "https://zoom.us/j/not-a-number",
    "https://teams.microsoft.com/l/meetup-join",
    "https://teams.microsoft.com/meetingOptions/?organizerId=1",
    "https://aka.ms/JoinTeamsMeeting", "https://help.webex.com/article",
    "https://acme.webex.com/wbxmjs/joinservice",
    "https://acme.webex.com/webappng/other/acme/meeting/info/abc",
    "https://acme.webex.com/acme/globalcallin.php?MTID=1", "https://whereby.com",
    "https://whereby.com/information/tos", "https://docs.whereby.com/start",
    "https://meet.jit.si/static/dialInInfo.html?room=TeamSync",
    // Not addresses at all.
    "", "   ", "https://", "Room 5/2", "jane@zoom.us/j/1", "http://[", "::::",
  ])
  func refusesEverythingElse(address: String) {
    #expect(MeetingLinkParser.link(url: URL(string: address)) == nil)
    #expect(MeetingLinkParser.link(location: address) == nil)
    #expect(MeetingLinkParser.link(notes: "Join: \(address)") == nil)
  }

  @Test(arguments: [
    "http://zoom.us/j/1", "http://zoom.us/j/1?next=https://example.com",
    "HTTPS://Zoom.US/j/1", "zoom.us/j/1", "Link:https://zoom.us/j/1",
  ])
  func alwaysProducesHTTPS(text: String) {
    let link = MeetingLinkParser.link(location: text)
    #expect(link?.provider == .zoom)
    #expect(link?.url.scheme == "https")
    #expect(link?.url.path == "/j/1")
  }

  @Test func findsMeetingAmongOtherLinks() {
    let notes = """
      Agenda: https://docs.google.com/document/d/1. Dial in: https://acme.webex.com/acme/globalcallin.php?MTID=1
      ________________
      Join on your computer: https://us02web.zoom.us/j/1234567890?pwd=QUJD.1.
      Or https://meet.google.com/abc-defg-hij
      """
    #expect(
      MeetingLinkParser.link(notes: notes)?.url.absoluteString
        == "https://us02web.zoom.us/j/1234567890?pwd=QUJD.1")
  }

  @Test func prefersURLThenLocationThenNotes() {
    let zoom = "https://zoom.us/j/1"
    let meet = "https://meet.google.com/abc-defg-hij"
    let jitsi = "https://meet.jit.si/Room"
    let page = URL(string: "https://example.com/event")

    #expect(
      MeetingLinkParser.link(url: URL(string: zoom), location: meet, notes: jitsi)?.provider
        == .zoom)
    #expect(
      MeetingLinkParser.link(url: page, location: meet, notes: jitsi)?.provider == .googleMeet)
    #expect(
      MeetingLinkParser.link(url: page, location: "Room 5", notes: jitsi)?.provider == .jitsi)
    #expect(MeetingLinkParser.link(url: page, location: "Room 5", notes: nil) == nil)
  }

  @Test func unwrapsMailServerRedirectsToKnownProvidersOnly() {
    let teams =
      "https://eur01.safelinks.protection.outlook.com/?url=https%3A%2F%2Fteams.microsoft.com%2Fl%2Fmeetup-join%2F19%253ameeting_a%2540thread.v2%2F0&data=05"
    #expect(
      MeetingLinkParser.link(notes: teams)?.url.absoluteString
        == "https://teams.microsoft.com/l/meetup-join/19%3ameeting_a%40thread.v2/0")
    #expect(
      MeetingLinkParser.link(
        notes: "https://www.google.com/url?q=https://zoom.us/j/1&amp;sa=D")?.provider == .zoom)

    for target in ["https%3A%2F%2Fevil.com", "javascript%3Aalert(1)", "file%3A%2F%2F%2Fetc"] {
      #expect(
        MeetingLinkParser.link(
          notes: "https://eur01.safelinks.protection.outlook.com/?url=\(target)") == nil)
    }
    for invalidWrapper in [
      "https://safelinks.protection.outlook.com.evil.com/?url=https://zoom.us/j/1",
      "https://.safelinks.protection.outlook.com/?url=https://zoom.us/j/1",
      "file://www.google.com/url?q=https://zoom.us/j/1",
      "javascript://www.google.com/url?q=https://zoom.us/j/1",
      "ftp://eur01.safelinks.protection.outlook.com/?url=https://zoom.us/j/1",
      "https://user:pass@www.google.com/url?q=https://zoom.us/j/1",
      "https://www.google.com:8443/url?q=https://zoom.us/j/1",
    ] {
      #expect(MeetingLinkParser.link(url: URL(string: invalidWrapper)) == nil)
      #expect(MeetingLinkParser.link(notes: invalidWrapper) == nil)
    }
  }
}
