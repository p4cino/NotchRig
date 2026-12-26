import Foundation

/// The user's decision about letting Notch Hub control one browser through Apple Events.
enum BrowserAutomationAccess: Hashable, Sendable {
  case granted
  case denied
  case undetermined
}

/// Why a script did not produce an answer.
enum BrowserScriptFailure: Error, Equatable, Sendable {
  /// macOS refused the Apple Event (-1743): the permission is off.
  case notAuthorized
  case notRunning
  /// The script could not even be compiled for this browser: it is not installed.
  case notInstalled
  case timedOut
  case outputTooLarge
  case launchFailed
  case failed(code: Int?)
}

/// Everything the plugin needs from the system to read a browser. Tests replace it.
@MainActor
protocol BrowserAutomation: AnyObject {
  /// Every supported browser that is running. Needs no permission.
  func runningBrowsers() -> [BookmarkBrowser]

  /// The browser that owns the frontmost application, if it is a supported one.
  func frontmostBrowser() -> BookmarkBrowser?

  /// With `askingUser` this shows the system prompt when the user has not decided yet, and
  /// blocks until they answer. Only call it for a browser that is running.
  func automationAccess(for browser: BookmarkBrowser, askingUser: Bool) async
    -> BrowserAutomationAccess

  /// Runs the script and returns what it printed. Cancelling the task terminates the process.
  /// - Throws: `BrowserScriptFailure`.
  func run(_ script: BrowserCaptureScript) async throws -> String
}

/// Opens things for the user. Tests replace it, so that no test opens anything.
@MainActor
protocol BookmarkOpener: AnyObject {
  /// Opens a validated web URL in the default browser. Returns `false` if it could not.
  func open(_ url: URL) -> Bool

  /// Shows Privacy & Security › Automation.
  func openAutomationSettings()
}

/// Why the active tab could not be saved. `message` is the sentence the user reads.
enum BookmarkFailure: Error, Equatable, Sendable {
  case noBrowserRunning
  case browserNotRunning(BookmarkBrowser)
  case ambiguous([BookmarkBrowser])
  /// The user has not been asked yet: the Connect button asks.
  case needsConnection(BookmarkBrowser)
  case automationDenied(BookmarkBrowser)
  case noWindow(BookmarkBrowser)
  case noPage(BookmarkBrowser)
  /// The tab is not an `http` or `https` page, or its URL is not safe to keep.
  case unsupportedPage(BookmarkURL.Failure)
  case timedOut(BookmarkBrowser)
  case unreadableAnswer(BookmarkBrowser)
  case scriptFailed(BookmarkBrowser)
  case libraryFull

  /// For a Live Activity, which is only a few words wide.
  var shortMessage: String {
    switch self {
    case .noBrowserRunning: "No browser open"
    case .browserNotRunning(let browser): "\(browser.displayName) is not open"
    case .ambiguous: "Pick a browser"
    case .needsConnection(let browser): "Allow access to \(browser.displayName)"
    case .automationDenied: "Automation is off"
    case .noWindow: "No window open"
    case .noPage: "No page to save"
    case .unsupportedPage(.tooLong): "Address too long"
    case .unsupportedPage: "Not a web page"
    case .timedOut: "No answer in time"
    case .unreadableAnswer: "Unreadable answer"
    case .scriptFailed: "Request refused"
    case .libraryFull: "Library is full"
    }
  }

  var message: String {
    switch self {
    case .noBrowserRunning:
      "Open Safari, Chrome, Arc or Brave first."
    case .browserNotRunning(let browser):
      "\(browser.displayName) is not running."
    case .ambiguous:
      "Several browsers are open. Bring one forward, or pick one in Settings."
    case .needsConnection(let browser):
      "Allow Notch Hub to read the tab of \(browser.displayName)."
    case .automationDenied(let browser):
      "Automation for \(browser.displayName) is off in System Settings."
    case .noWindow(let browser):
      "\(browser.displayName) has no open window."
    case .noPage(let browser):
      "The front tab of \(browser.displayName) has no page to save."
    case .unsupportedPage(.tooLong):
      "This address is too long to save."
    case .unsupportedPage:
      "Only http and https pages can be saved."
    case .timedOut(let browser):
      "\(browser.displayName) did not answer in time."
    case .unreadableAnswer(let browser):
      "Could not read the page from \(browser.displayName)."
    case .scriptFailed(let browser):
      "\(browser.displayName) refused the request."
    case .libraryFull:
      "The bookmark library is full."
    }
  }
}
