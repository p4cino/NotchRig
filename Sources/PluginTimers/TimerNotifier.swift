/// Platform-abstracted completion notifications and sound playback for timers.
@MainActor
protocol TimerNotifier: Sendable {
  /// Requests notification authorization. Call only through `PluginContext.requestAccess(to:using:)`.
  func requestAuthorization() async -> Bool
  /// Posts a completion notification if authorized, and optionally plays the local completion sound.
  func notifyCompletion(title: String, body: String, playSound: Bool) async
  /// Plays the local completion sound without accessing notification APIs.
  func playSoundOnly()
}

/// Default notifier for Linux builds and deterministic unit tests.
@MainActor
struct NoOpTimerNotifier: TimerNotifier {
  func requestAuthorization() async -> Bool { false }
  func notifyCompletion(title: String, body: String, playSound: Bool) async {}
  func playSoundOnly() {}
}
