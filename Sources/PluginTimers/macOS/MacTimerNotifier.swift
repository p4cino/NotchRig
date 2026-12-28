#if os(macOS)
  import AppKit
  import Foundation
  import UserNotifications

  /// macOS completion alerts backed by `UNUserNotificationCenter` and `NSSound`.
  ///
  /// Every `UNUserNotificationCenter` call is gated on running inside an `.app` bundle because
  /// calling `UNUserNotificationCenter.current()` from unbundled CLI or `swift test` processes
  /// raises `NSInternalInconsistencyException`.
  @MainActor
  final class MacTimerNotifier: TimerNotifier {
    private static let completionSoundName = NSSound.Name("Glass")

    private let isAppBundle: Bool

    init(bundleURL: URL = Bundle.main.bundleURL) {
      isAppBundle = bundleURL.pathExtension.caseInsensitiveCompare("app") == .orderedSame
    }

    func requestAuthorization() async -> Bool {
      guard isAppBundle else { return false }
      do {
        return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
      } catch {
        return false
      }
    }

    func notifyCompletion(title: String, body: String, playSound: Bool) {
      if playSound {
        playSoundOnly()
      }
      guard isAppBundle else { return }
      Task { @MainActor in
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard Self.canDeliverNotifications(settings.authorizationStatus) else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(
          identifier: "dev.notchhub.timers.\(UUID().uuidString)",
          content: content,
          trigger: nil
        )
        try? await center.add(request)
      }
    }

    func playSoundOnly() {
      if let sound = NSSound(named: Self.completionSoundName) {
        sound.play()
      } else {
        NSSound.beep()
      }
    }

    private static func canDeliverNotifications(_ status: UNAuthorizationStatus) -> Bool {
      switch status {
      case .authorized, .provisional: true
      case .notDetermined, .denied: false
      @unknown default: false
      }
    }
  }
#endif
