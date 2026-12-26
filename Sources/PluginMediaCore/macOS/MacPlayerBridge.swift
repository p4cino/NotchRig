#if os(macOS)
  import AppKit
  import ApplicationServices

  /// Connects a scripted player to the real system.
  @MainActor
  public final class MacPlayerBridge: NSObject, PlayerBridge {
    private let bundleIdentifier: String
    private let notificationName: Notification.Name
    private var onEvent: (@MainActor (PlayerEvent) -> Void)?

    public init(bundleIdentifier: String, notificationName: String) {
      self.bundleIdentifier = bundleIdentifier
      self.notificationName = Notification.Name(notificationName)
    }

    // MARK: Application

    public var isRunning: Bool {
      NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
        .contains { !$0.isTerminated }
    }

    /// Asynchronous, because opening a freshly downloaded app waits for the user to confirm it.
    public func launch() async throws {
      let workspace = NSWorkspace.shared
      guard let url = workspace.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
        throw MediaError.playerNotInstalled
      }
      do {
        _ = try await workspace.openApplication(at: url, configuration: .init())
      } catch {
        throw MediaError.launchFailed
      }
    }

    // MARK: Events

    public func startObserving(_ onEvent: @escaping @MainActor (PlayerEvent) -> Void) {
      stopObserving()
      self.onEvent = onEvent
      // AppKit holds back distributed notifications while an app is inactive, and Notch Hub
      // always is. Only this variant of `addObserver` can opt out.
      DistributedNotificationCenter.default().addObserver(
        self, selector: #selector(playerDidChange), name: notificationName, object: nil,
        suspensionBehavior: .deliverImmediately)

      let workspaceCenter = NSWorkspace.shared.notificationCenter
      workspaceCenter.addObserver(
        self, selector: #selector(applicationDidLaunch),
        name: NSWorkspace.didLaunchApplicationNotification, object: nil)
      workspaceCenter.addObserver(
        self, selector: #selector(applicationDidTerminate),
        name: NSWorkspace.didTerminateApplicationNotification, object: nil)
    }

    public func stopObserving() {
      onEvent = nil
      DistributedNotificationCenter.default().removeObserver(self)
      NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    @objc private func playerDidChange(_ notification: Notification) {
      var values: [String: String] = [:]
      for case (let key as String, let value) in notification.userInfo ?? [:] {
        values[key] = "\(value)"
      }
      onEvent?(.notification(PlayerNotification(values)))
    }

    @objc private func applicationDidLaunch(_ notification: Notification) {
      if concernsPlayer(notification) {
        onEvent?(.launched)
      }
    }

    @objc private func applicationDidTerminate(_ notification: Notification) {
      if concernsPlayer(notification) {
        onEvent?(.terminated)
      }
    }

    private func concernsPlayer(_ notification: Notification) -> Bool {
      let application =
        notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
      return application?.bundleIdentifier == bundleIdentifier
    }

    // MARK: Apple Events

    public func automationAccess(askingUser: Bool) async -> AutomationAccess {
      let bundleIdentifier = bundleIdentifier
      return await withCheckedContinuation { continuation in
        // The call blocks until the user answers the prompt.
        DispatchQueue.global(qos: .userInitiated).async {
          continuation.resume(
            returning: Self.determineAccess(to: bundleIdentifier, askingUser: askingUser))
        }
      }
    }

    public func run(_ script: PlayerScript) async throws -> String {
      try await ScriptRunner.run(script)
    }

    private nonisolated static func determineAccess(
      to bundleIdentifier: String,
      askingUser: Bool
    ) -> AutomationAccess {
      let target = NSAppleEventDescriptor(bundleIdentifier: bundleIdentifier)
      return withExtendedLifetime(target) {
        guard let address = target.aeDesc else { return .undetermined }
        let status = AEDeterminePermissionToAutomateTarget(
          address, AEEventClass(typeWildCard), AEEventID(typeWildCard), askingUser)
        return switch Int(status) {
        case Int(noErr): .granted
        case Int(errAEEventNotPermitted): .denied
        // The user has not been asked, or the player has just quit.
        default: .undetermined
        }
      }
    }
  }
#endif
