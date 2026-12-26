import Foundation

enum CalendarAccess: Hashable, Sendable {
  /// macOS will show a prompt when asked.
  case undetermined
  /// Only the user can change this, in System Settings.
  case denied
  case granted
}

/// Where events come from: EventKit in the app, a mock in tests.
@MainActor
protocol CalendarEventSource: AnyObject {
  /// Current authorization. Reading it never prompts.
  var access: CalendarAccess { get }

  /// Shows the macOS prompt. Call it only through `PluginContext.requestAccess(to:using:)`.
  func requestAccess() async throws -> Bool

  /// Reads all events that overlap `interval`.
  /// - Parameter syncing: Ask the accounts for remote changes first.
  func snapshot(of interval: DateInterval, syncing: Bool) async -> CalendarSnapshot

  /// Calls `onChange` whenever events may have changed, until the surrounding task is cancelled.
  func observeChanges(_ onChange: @escaping @MainActor () -> Void) async
}
