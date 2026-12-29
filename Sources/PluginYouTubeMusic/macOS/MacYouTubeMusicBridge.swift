#if os(macOS)
  import AppKit
  import ApplicationServices
  import Foundation
  import PluginMediaCore
  import ProcessSpawn

  /// Connects `YouTubeMusicProvider` to macOS browsers via `NSWorkspace`, Apple Events permission
  /// checks, and `/usr/bin/osascript` without ever prompting outside user actions.
  @MainActor
  final class MacYouTubeMusicBridge: NSObject, YouTubeMusicBridge {
    private static let osascriptURL = URL(fileURLWithPath: "/usr/bin/osascript")
    /// Hard backstop above AppleScript's own timeout so a wedged `osascript` cannot block actions.
    private static let scriptTimeout: TimeInterval = 15
    private let tracker = SubprocessTracker()
    private var onEvent: (@MainActor (YouTubeMusicBrowserEvent) -> Void)?

    func runningBrowsers() -> [YouTubeMusicBrowser] {
      YouTubeMusicBrowser.allCases.filter { browser in
        NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleIdentifier)
          .contains { !$0.isTerminated }
      }
    }

    func startObserving(_ onEvent: @escaping @MainActor (YouTubeMusicBrowserEvent) -> Void) {
      stopObserving()
      tracker.begin()
      self.onEvent = onEvent

      let center = NSWorkspace.shared.notificationCenter
      center.addObserver(
        self,
        selector: #selector(applicationDidLaunch(_:)),
        name: NSWorkspace.didLaunchApplicationNotification,
        object: nil
      )
      center.addObserver(
        self,
        selector: #selector(applicationDidTerminate(_:)),
        name: NSWorkspace.didTerminateApplicationNotification,
        object: nil
      )
      center.addObserver(
        self,
        selector: #selector(applicationDidDeactivate(_:)),
        name: NSWorkspace.didDeactivateApplicationNotification,
        object: nil
      )
    }

    func stopObserving() {
      onEvent = nil
      NSWorkspace.shared.notificationCenter.removeObserver(self)
      tracker.killAllSynchronously()
    }

    func automationAccess(
      for browser: YouTubeMusicBrowser,
      askingUser: Bool
    ) async -> AutomationAccess {
      let bundleIdentifier = browser.bundleIdentifier
      return await withCheckedContinuation { continuation in
        // Blocks until the user responds when `askingUser` is true.
        DispatchQueue.global(qos: .userInitiated).async {
          continuation.resume(
            returning: Self.determineAccess(to: bundleIdentifier, askingUser: askingUser))
        }
      }
    }

    func run(_ script: YouTubeMusicCommandScript) async throws -> String {
      let result = try await BoundedSubprocess.run(
        executable: Self.osascriptURL,
        // `--` prevents script arguments starting with `-` from being parsed as options.
        arguments: ["-e", script.source, "--"] + script.arguments,
        tracker: tracker,
        maxOutputBytes: YouTubeMusicParser.maximumPayloadBytes,
        maxErrorBytes: BoundedSubprocess.defaultMaxErrorBytes,
        timeout: Self.scriptTimeout
      )
      guard result.status == 0 else {
        throw YouTubeMusicScript.error(from: result.errorOutput)
      }
      return result.output.hasSuffix("\n") ? String(result.output.dropLast()) : result.output
    }

    func openYouTubeMusic(in browser: YouTubeMusicBrowser?) async throws {
      guard let url = URL(string: YouTubeMusicScript.youTubeMusicOrigin) else {
        throw MediaError.launchFailed
      }
      let workspace = NSWorkspace.shared
      if let browser {
        guard
          let appURL = workspace.urlForApplication(withBundleIdentifier: browser.bundleIdentifier)
        else {
          throw MediaError.playerNotInstalled
        }
        do {
          _ = try await workspace.open(
            [url],
            withApplicationAt: appURL,
            configuration: .init()
          )
        } catch {
          throw MediaError.launchFailed
        }
        return
      }
      guard workspace.open(url) else {
        throw MediaError.launchFailed
      }
    }

    isolated deinit {
      stopObserving()
    }

    @objc private func applicationDidLaunch(_ notification: Notification) {
      if let browser = browser(from: notification) {
        onEvent?(.launched(browser))
      }
    }

    @objc private func applicationDidTerminate(_ notification: Notification) {
      if let browser = browser(from: notification) {
        onEvent?(.terminated(browser))
      }
    }

    @objc private func applicationDidDeactivate(_ notification: Notification) {
      if let browser = browser(from: notification) {
        onEvent?(.deactivated(browser))
      }
    }

    private func browser(from notification: Notification) -> YouTubeMusicBrowser? {
      let app =
        notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
      guard let bundleID = app?.bundleIdentifier else { return nil }
      return YouTubeMusicBrowser.browser(forBundleIdentifier: bundleID)
    }

    private nonisolated static func determineAccess(
      to bundleIdentifier: String,
      askingUser: Bool
    ) -> AutomationAccess {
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
