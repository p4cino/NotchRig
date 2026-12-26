import Foundation

/// Why a task or note was not added.
public enum TaskCaptureError: Error, Equatable, Sendable {
  /// Nothing but white space.
  case empty
  case tooLong
  case limitReached
  /// `scheduledOn` is too far in the past or future to be shown in the planner.
  case invalidDay
  /// The local database could not be opened or written.
  case storageUnavailable
  /// The plugin is switched off.
  case notRunning
}

/// The entry point through which another feature, such as voice capture, adds tasks and notes.
///
/// Every parameter and result is a plain Foundation value, so the protocol can move into the SDK
/// unchanged once the host can route a command with a payload to a plugin (`PluginCommand` has no
/// payload today, and plugins cannot call each other). The Command Palette and the quick-add field
/// use the same two methods, so a caller gets the same validation as the user.
@MainActor
public protocol TaskCapture: AnyObject {
  /// Adds a task and returns its identifier. It goes to the inbox, or to the day that contains
  /// `scheduledOn` in the user's calendar.
  @discardableResult
  func addTask(title: String, scheduledOn: Date?) throws(TaskCaptureError) -> UUID

  /// Adds a quick note and returns its identifier.
  @discardableResult
  func addNote(text: String) throws(TaskCaptureError) -> UUID
}

extension TaskCaptureError {
  init(_ error: PlannerError) {
    switch error {
    case .empty: self = .empty
    case .tooLong: self = .tooLong
    case .limitReached: self = .limitReached
    case .invalidDay: self = .invalidDay
    case .notRunning: self = .notRunning
    // Not found cannot happen while adding.
    case .storageUnavailable, .notFound: self = .storageUnavailable
    }
  }
}
