import Foundation

/// The AppleScript that reads the active tab of one browser.
///
/// There are exactly four, and each is a string literal below. Nothing is interpolated into
/// them: not a bookmark, not a title, not a URL, not a setting. The initializer is private, so the
/// only values that exist are the four constants, and they take no arguments. What the browser
/// answers is parsed as data by `parse(_:)`; it is never evaluated.
///
/// Each script asks `is running` before it addresses the browser, which sends no event and does not
/// launch it. Only a browser that quits in the instant between that check and the `tell` could be
/// started again by AppleScript.
struct BrowserCaptureScript: Hashable, Sendable {
  let browser: BookmarkBrowser
  let source: String

  private init(_ browser: BookmarkBrowser, _ source: String) {
    self.browser = browser
    self.source = source
  }

  static func script(for browser: BookmarkBrowser) -> BrowserCaptureScript {
    switch browser {
    case .safari: safari
    case .chrome: chrome
    case .arc: arc
    case .brave: brave
    }
  }

  static let safari = BrowserCaptureScript(
    .safari,
    """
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
  )

  static let chrome = BrowserCaptureScript(
    .chrome,
    """
    with timeout of 6 seconds
      if application id "com.google.Chrome" is not running then return "not-running"
      tell application id "com.google.Chrome"
        if (count of windows) is 0 then return "no-window"
        try
          set theURL to URL of active tab of front window
        on error
          return "no-page"
        end try
        if theURL is missing value then return "no-page"
        try
          set theTitle to title of active tab of front window
        on error
          set theTitle to ""
        end try
        if theTitle is missing value then set theTitle to ""
        return "page" & (ASCII character 31) & theURL & (ASCII character 31) & theTitle
      end tell
    end timeout
    """
  )

  static let arc = BrowserCaptureScript(
    .arc,
    """
    with timeout of 6 seconds
      if application id "company.thebrowser.Browser" is not running then return "not-running"
      tell application id "company.thebrowser.Browser"
        if (count of windows) is 0 then return "no-window"
        try
          set theURL to URL of active tab of front window
        on error
          return "no-page"
        end try
        if theURL is missing value then return "no-page"
        try
          set theTitle to title of active tab of front window
        on error
          set theTitle to ""
        end try
        if theTitle is missing value then set theTitle to ""
        return "page" & (ASCII character 31) & theURL & (ASCII character 31) & theTitle
      end tell
    end timeout
    """
  )

  static let brave = BrowserCaptureScript(
    .brave,
    """
    with timeout of 6 seconds
      if application id "com.brave.Browser" is not running then return "not-running"
      tell application id "com.brave.Browser"
        if (count of windows) is 0 then return "no-window"
        try
          set theURL to URL of active tab of front window
        on error
          return "no-page"
        end try
        if theURL is missing value then return "no-page"
        try
          set theTitle to title of active tab of front window
        on error
          set theTitle to ""
        end try
        if theTitle is missing value then set theTitle to ""
        return "page" & (ASCII character 31) & theURL & (ASCII character 31) & theTitle
      end tell
    end timeout
    """
  )

  // MARK: Answer

  /// What a script answered.
  enum Reading: Equatable, Sendable {
    case page(url: String, title: String)
    case noWindow
    /// The front window shows nothing with a URL: a new tab, the Settings window.
    case noPage
    case notRunning
  }

  struct MalformedAnswer: Error, Equatable {}

  private static let separator: Unicode.Scalar = "\u{1F}"

  /// Reads the answer as data. The answer is a tag, and for a page also two ASCII Unit
  /// Separators: tag, URL, title. The title is everything after the second separator and may hold
  /// anything, including newlines, quotes, AppleScript text and more separators; it is never
  /// interpreted. `osascript` ends its answer with one newline, which is removed (one, so that a
  /// title that ends with a newline keeps it).
  static func parse(_ output: String) throws(MalformedAnswer) -> Reading {
    // Scalars, not Characters: "\r\n" is one Character, and a title may end with either.
    var scalars = output.unicodeScalars
    if scalars.last == "\n" { scalars.removeLast() }
    guard let first = scalars.firstIndex(of: separator) else {
      switch String(scalars) {
      case "not-running": return .notRunning
      case "no-window": return .noWindow
      case "no-page": return .noPage
      default: throw MalformedAnswer()
      }
    }
    guard String(scalars[scalars.startIndex..<first]) == "page" else { throw MalformedAnswer() }
    let afterTag = scalars.index(after: first)
    guard let second = scalars[afterTag...].firstIndex(of: separator) else {
      throw MalformedAnswer()
    }
    let url = String(scalars[afterTag..<second])
    guard !url.isEmpty else { return .noPage }
    return .page(url: url, title: String(scalars[scalars.index(after: second)...]))
  }
}
