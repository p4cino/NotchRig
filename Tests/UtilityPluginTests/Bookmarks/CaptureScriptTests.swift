import Foundation
import Testing

@testable import PluginBookmarks

struct CaptureScriptTests {
  /// The Safari script, written out in full. The Chromium ones differ only in the bundle id and
  /// in two words of the dictionary, so a change to any source has to change this file too.
  private static let safariSource = """
    with timeout of 6 seconds
      if application id "com.apple.Safari" is not running then return "not-running"
      tell application id "com.apple.Safari"
        if (count of windows) is 0 then return "no-window"
        try
          set theURL to URL of current tab of front window
        on error
          return "no-page"
        end try
        if theURL is missing value then return "no-page"
        try
          set theTitle to name of current tab of front window
        on error
          set theTitle to ""
        end try
        if theTitle is missing value then set theTitle to ""
        return "page" & (ASCII character 31) & theURL & (ASCII character 31) & theTitle
      end tell
    end timeout
    """

  private static func chromiumSource(bundleIdentifier: String) -> String {
    safariSource
      .replacingOccurrences(of: "com.apple.Safari", with: bundleIdentifier)
      .replacingOccurrences(of: "current tab of front window", with: "active tab of front window")
      .replacingOccurrences(of: "name of active", with: "title of active")
  }

  @Test func safariScriptIsTheConstantThatWasReviewed() {
    #expect(BrowserCaptureScript.script(for: .safari).source == Self.safariSource)
  }

  @Test(arguments: [BookmarkBrowser.chrome, .arc, .brave])
  func chromiumScriptsAreTheConstantsThatWereReviewed(browser: BookmarkBrowser) {
    #expect(
      BrowserCaptureScript.script(for: browser).source
        == Self.chromiumSource(bundleIdentifier: browser.bundleIdentifier))
  }

  @Test(arguments: BookmarkBrowser.allCases)
  func scriptNamesOnlyItsOwnBrowserAndNothingElse(browser: BookmarkBrowser) {
    let source = BrowserCaptureScript.script(for: browser).source
    #expect(BrowserCaptureScript.script(for: browser).browser == browser)
    #expect(source.components(separatedBy: "application id").count == 3)  // guard and tell
    for other in BookmarkBrowser.allCases where other != browser {
      #expect(!source.contains(other.bundleIdentifier))
    }
    #expect(source.contains("with timeout of 6 seconds"))
    #expect(source.components(separatedBy: "tell application").count == 2)
  }

  /// A second line of defense behind the exact-text tests: a new verb cannot slip in.
  @Test(arguments: BookmarkBrowser.allCases)
  func scriptHasNoWayToRunCodeOrChangeAnything(browser: BookmarkBrowser) {
    let source = BrowserCaptureScript.script(for: browser).source.lowercased()
    for forbidden in [
      "do shell script", "run script", "load script", "system events", "activate", "launch",
      "quit", "open location", "make new", "delete", "close", "set URL", "execute",
      "javascript", "osascript", "keystroke", "click", "argv",
    ] {
      #expect(!source.contains(forbidden.lowercased()), "\(browser) contains \(forbidden)")
    }
  }

  @Test func theFourScriptsAreDistinct() {
    let sources = Set(BookmarkBrowser.allCases.map { BrowserCaptureScript.script(for: $0).source })
    #expect(sources.count == 4)
  }

  // MARK: Parsing the answer

  private func parse(_ text: String) throws -> BrowserCaptureScript.Reading {
    try BrowserCaptureScript.parse(text)
  }

  @Test func readsPageAsUrlAndTitle() throws {
    #expect(
      try parse("page\u{1F}https://example.com/a?b=1\u{1F}Example\n")
        == .page(url: "https://example.com/a?b=1", title: "Example"))
  }

  @Test func readsTheStatusAnswers() throws {
    #expect(try parse("no-window\n") == .noWindow)
    #expect(try parse("no-page\n") == .noPage)
    #expect(try parse("not-running\n") == .notRunning)
    #expect(try parse("not-running") == .notRunning)
  }

  @Test func titleMayHoldAnythingAndStaysData() throws {
    let hostile = [
      #"Quote " and ' and \ "#,
      "line one\nline two\r\nline three",
      #"" & (do shell script "touch /tmp/pwned") & ""#,
      "end tell\ntell application \"Finder\" to quit",
      "with\u{1F}unit\u{1F}separators",
      "page\u{1F}https://evil.example/",
      "\u{202E}reversed\u{202C}",
      "",
    ]
    for title in hostile {
      #expect(
        try parse("page\u{1F}https://example.com/\u{1F}\(title)\n")
          == .page(url: "https://example.com/", title: title))
    }
  }

  @Test func removesExactlyOneTrailingNewline() throws {
    #expect(
      try parse("page\u{1F}https://example.com/\u{1F}Title\n\n")
        == .page(url: "https://example.com/", title: "Title\n"))
    #expect(
      try parse("page\u{1F}https://example.com/\u{1F}Title\r\n")
        == .page(url: "https://example.com/", title: "Title\r"))
    #expect(
      try parse("page\u{1F}https://example.com/\u{1F}Title")
        == .page(url: "https://example.com/", title: "Title"))
  }

  @Test func emptyUrlIsNoPage() throws {
    #expect(try parse("page\u{1F}\u{1F}Title\n") == .noPage)
  }

  @Test(arguments: [
    "", "\n", "page", "page\u{1F}https://example.com/", "PAGE\u{1F}https://example.com/\u{1F}x",
    "shell\u{1F}https://example.com/\u{1F}x", "no-window\u{1F}x", "garbage", " no-page",
    "https://example.com/",
  ])
  func rejectsAnythingElse(text: String) {
    #expect(throws: BrowserCaptureScript.MalformedAnswer.self) { try parse(text) }
  }
}

struct OsascriptDiagnosticsTests {
  @Test(arguments: [
    (
      "execution error: Not authorized to send Apple events to Safari. (-1743)",
      BrowserScriptFailure.notAuthorized
    ),
    ("execution error: Application isn’t running. (-600)", .notRunning),
    ("execution error: Safari got an error: AppleEvent timed out. (-1712)", .timedOut),
    ("0:40: syntax error: Can’t get application id \"com.brave.Browser\". (-1728)", .notInstalled),
    ("execution error: Can’t get window 1. (-1728)", .failed(code: -1728)),
    ("execution error: something odd (-10000)", .failed(code: -10000)),
    ("no number here", .failed(code: nil)),
    ("", .failed(code: nil)),
  ])
  func mapsErrorOutput(text: String, expected: BrowserScriptFailure) {
    #expect(OsascriptDiagnostics.failure(fromErrorOutput: text) == expected)
  }

  @Test func readsTheLastNumberInParentheses() {
    #expect(OsascriptDiagnostics.errorCode(in: "a (1) b (-1743)") == -1743)
  }
}

struct BrowserSelectionTests {
  private func resolve(
    _ preference: BrowserPreference = .automatic,
    front: BookmarkBrowser? = nil,
    running: [BookmarkBrowser]
  ) -> BrowserSelection {
    BrowserSelection.resolve(preference: preference, frontmost: front, running: running)
  }

  @Test func frontmostSupportedBrowserWins() {
    #expect(resolve(front: .arc, running: [.safari, .arc]) == .browser(.arc))
  }

  @Test func theOnlyRunningBrowserIsUsedWhenNoneIsInFront() {
    #expect(resolve(running: [.brave]) == .browser(.brave))
  }

  @Test func severalRunningAndNoneInFrontIsAmbiguousInStableOrder() {
    #expect(resolve(running: [.brave, .safari]) == .ambiguous([.safari, .brave]))
  }

  @Test func nothingRunning() {
    #expect(resolve(running: []) == .noBrowserRunning)
  }

  @Test func aFrontBrowserThatIsNotReportedRunningIsIgnored() {
    #expect(resolve(front: .arc, running: [.safari]) == .browser(.safari))
  }

  @Test func aChosenBrowserOverridesTheFrontOne() {
    #expect(resolve(.chrome, front: .safari, running: [.safari, .chrome]) == .browser(.chrome))
  }

  @Test func aChosenBrowserThatIsNotRunningIsNotReplaced() {
    #expect(resolve(.chrome, front: .safari, running: [.safari]) == .notRunning(.chrome))
  }

  @Test func everyPreferenceMapsToItsBrowser() {
    #expect(BrowserPreference.automatic.specificBrowser == nil)
    for browser in BookmarkBrowser.allCases {
      #expect(BrowserPreference(rawValue: browser.rawValue)?.specificBrowser == browser)
    }
    #expect(BookmarkBrowser.browser(forBundleIdentifier: "com.google.Chrome") == .chrome)
    #expect(BookmarkBrowser.browser(forBundleIdentifier: "com.apple.finder") == nil)
  }
}
