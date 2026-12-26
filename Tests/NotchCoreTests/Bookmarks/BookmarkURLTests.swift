import Foundation
import Testing

@testable import PluginBookmarks

struct BookmarkURLTests {
  @Test(arguments: [
    "https://example.com", "http://example.com/path?q=1#top", "HTTPS://EXAMPLE.COM/",
    "https://example.com:8443/a", "https://sub.example.co.uk/a/b/c?x=y&z=%20",
    "https://xn--bcher-kva.example/", "  https://example.com/  ", "https://[::1]:3000/x",
    "https://example.com/#/inbox",
  ])
  func acceptsWebPages(text: String) throws {
    let page = try BookmarkURL.validate(text)
    #expect(page.url.scheme == "http" || page.url.scheme == "https")
    #expect(page.string == text.trimmingCharacters(in: .whitespaces))
  }

  @Test(arguments: [
    ("javascript:alert(1)", BookmarkURL.Failure.unsupportedScheme),
    ("JavaScript:alert(document.cookie)", .unsupportedScheme),
    ("file:///etc/passwd", .unsupportedScheme),
    ("data:text/html,<script>alert(1)</script>", .unsupportedScheme),
    ("about:blank", .unsupportedScheme),
    ("chrome://newtab/", .unsupportedScheme),
    ("arc://boost", .unsupportedScheme),
    ("favorites://", .unsupportedScheme),
    ("ftp://example.com/file", .unsupportedScheme),
    ("vbscript:msgbox", .unsupportedScheme),
    ("x-apple.systempreferences:com.apple.preference.security", .unsupportedScheme),
    ("tel:+48123456789", .unsupportedScheme),
    ("//example.com/x", .malformed),
    ("https://example.com:99999/", .malformed),
    ("1http://example.com", .malformed),
    ("example.com", .malformed),
    ("", .empty),
    ("   \n", .empty),
    ("https://", .malformed),
    ("https:///path", .malformed),
    ("http:/example.com", .malformed),
    ("https://user:secret@example.com/", .credentials),
    ("https://user@example.com/", .credentials),
    ("https://example.com/a b", .malformed),
    ("https://example.com/\nsecond", .malformed),
    ("https://example.com/\u{0}", .malformed),
    ("https://exa\tmple.com/", .malformed),
    ("https://good.com\\@evil.com/", .malformed),
    ("https://example.com/\u{202E}gpj.exe", .malformed),
    ("https://exa\u{200B}mple.com/", .malformed),
    ("http://exa mple.com", .malformed),
    (String(repeating: "a", count: BookmarkURL.maximumLength + 1), .tooLong),
  ])
  func refusesEverythingElse(text: String, failure: BookmarkURL.Failure) {
    #expect(throws: failure) { try BookmarkURL.validate(text) }
  }

  @Test func acceptsTheLongestAddress() throws {
    let text =
      "https://example.com/" + String(repeating: "a", count: BookmarkURL.maximumLength - 20)
    #expect(text.count == BookmarkURL.maximumLength)
    _ = try BookmarkURL.validate(text)
  }

  @Test func sameKeyForTheSamePage() throws {
    let same = [
      "https://example.com", "https://example.com/", "HTTPS://Example.COM/",
      "https://example.com:443/", "https://example.com./", "https://example.com/#section",
      "https://example.com/#",
    ]
    let keys = try Set(same.map { try BookmarkURL.validate($0).key })
    #expect(keys == ["https://example.com/"])
  }

  @Test func defaultPortDependsOnTheScheme() throws {
    #expect(try BookmarkURL.validate("http://example.com:80/").key == "http://example.com/")
    #expect(try BookmarkURL.validate("http://example.com:443/").key == "http://example.com:443/")
    #expect(try BookmarkURL.validate("https://example.com:80/").key == "https://example.com:80/")
  }

  @Test func differentPagesKeepDifferentKeys() throws {
    let distinct = [
      "https://example.com/a", "https://example.com/A", "https://example.com/a?x=1",
      "http://example.com/a", "https://example.org/a", "https://example.com:8080/a",
      "https://example.com/a#/route", "https://example.com/a#!/route",
    ]
    let keys = try Set(distinct.map { try BookmarkURL.validate($0).key })
    #expect(keys.count == distinct.count)
  }

  @Test func displayHostDropsWww() throws {
    #expect(try BookmarkURL.validate("https://www.example.com/a").displayHost == "example.com")
    #expect(
      try BookmarkURL.validate("https://docs.example.com/a").displayHost == "docs.example.com")
  }
}
