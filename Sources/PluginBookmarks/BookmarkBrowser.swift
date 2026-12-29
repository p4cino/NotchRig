import Foundation

/// The browsers whose active tab can be saved.
public enum BookmarkBrowser: String, CaseIterable, Codable, Identifiable, Sendable {
  case safari
  case chrome
  case arc
  case brave

  public var id: String { rawValue }

  public var bundleIdentifier: String {
    switch self {
    case .safari: "com.apple.Safari"
    case .chrome: "com.google.Chrome"
    case .arc: "company.thebrowser.Browser"
    case .brave: "com.brave.Browser"
    }
  }

  public var displayName: String {
    switch self {
    case .safari: "Safari"
    case .chrome: "Chrome"
    case .arc: "Arc"
    case .brave: "Brave"
    }
  }

  public static func browser(forBundleIdentifier bundleIdentifier: String) -> BookmarkBrowser? {
    allCases.first { $0.bundleIdentifier == bundleIdentifier }
  }
}

/// Which browser "save the current tab" reads: the frontmost supported one, or a fixed choice.
public enum BrowserPreference: String, CaseIterable, Codable, Identifiable, Sendable {
  case automatic
  case safari
  case chrome
  case arc
  case brave

  public var id: String { rawValue }

  public var displayName: String {
    switch self {
    case .automatic: L10n.string("Frontmost browser")
    case .safari: BookmarkBrowser.safari.displayName
    case .chrome: BookmarkBrowser.chrome.displayName
    case .arc: BookmarkBrowser.arc.displayName
    case .brave: BookmarkBrowser.brave.displayName
    }
  }

  public var specificBrowser: BookmarkBrowser? {
    switch self {
    case .automatic: nil
    case .safari: .safari
    case .chrome: .chrome
    case .arc: .arc
    case .brave: .brave
    }
  }
}

/// Decides which browser to read. Pure, so every case is a unit test.
enum BrowserSelection: Equatable {
  case browser(BookmarkBrowser)
  /// No supported browser is running.
  case noBrowserRunning
  /// The browser the user picked in settings is not running.
  case notRunning(BookmarkBrowser)
  /// Several browsers are running and none of them is in front.
  case ambiguous([BookmarkBrowser])

  /// - Parameters:
  ///   - frontmost: The browser that owns the frontmost application, if it is a supported one.
  ///   - running: Every supported browser that is running.
  static func resolve(
    preference: BrowserPreference,
    frontmost: BookmarkBrowser?,
    running: [BookmarkBrowser]
  ) -> BrowserSelection {
    if let chosen = preference.specificBrowser {
      return running.contains(chosen) ? .browser(chosen) : .notRunning(chosen)
    }
    if let frontmost, running.contains(frontmost) {
      return .browser(frontmost)
    }
    let ordered = BookmarkBrowser.allCases.filter(running.contains)
    switch ordered.count {
    case 0: return .noBrowserRunning
    case 1: return .browser(ordered[0])
    default: return .ambiguous(ordered)
    }
  }
}
