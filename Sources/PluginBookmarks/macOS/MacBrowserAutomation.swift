#if os(macOS)
  import AppKit
  import ApplicationServices

  /// Connects the plugin to the browsers: who is running and in front, whether Automation is
  /// allowed, and `osascript`. Nothing here prompts unless `askingUser` is true.
  @MainActor
  final class MacBrowserAutomation: BrowserAutomation {
    private let runner = OsascriptRunner()

    func runningBrowsers() -> [BookmarkBrowser] {
      BookmarkBrowser.allCases.filter { browser in
        NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleIdentifier)
          .contains { !$0.isTerminated }
      }
    }

    func frontmostBrowser() -> BookmarkBrowser? {
      NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        .flatMap(BookmarkBrowser.browser(forBundleIdentifier:))
    }

    func automationAccess(
      for browser: BookmarkBrowser,
      askingUser: Bool
    ) async -> BrowserAutomationAccess {
      let bundleIdentifier = browser.bundleIdentifier
      return await withCheckedContinuation { continuation in
        // Blocks until the user answers when `askingUser` is true, so never on the main thread.
        DispatchQueue.global(qos: .userInitiated).async {
          continuation.resume(
            returning: Self.determineAccess(to: bundleIdentifier, askingUser: askingUser))
        }
      }
    }

    func run(_ script: BrowserCaptureScript) async throws -> String {
      try await runner.run(source: script.source)
    }

    private nonisolated static func determineAccess(
      to bundleIdentifier: String,
      askingUser: Bool
    ) -> BrowserAutomationAccess {
      let target = NSAppleEventDescriptor(bundleIdentifier: bundleIdentifier)
      return withExtendedLifetime(target) {
        guard let address = target.aeDesc else { return .undetermined }
        let status = AEDeterminePermissionToAutomateTarget(
          address,
          AEEventClass(typeWildCard),
          AEEventID(typeWildCard),
          askingUser
        )
        return switch Int(status) {
        case Int(noErr): .granted
        case Int(errAEEventNotPermitted): .denied
        default: .undetermined
        }
      }
    }
  }
#endif
