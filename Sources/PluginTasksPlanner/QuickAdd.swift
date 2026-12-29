import Foundation

enum QuickAddKind: Hashable, Sendable {
  case task
  case note
}

/// Where a quick-added task goes.
enum QuickAddTarget: Hashable, CaseIterable, Sendable {
  case inbox
  case today
  case tomorrow
}

enum QuickAddOutcome: Equatable, Sendable {
  case accepted
  /// Short text for the user. The field stays open so that the input is not lost.
  case rejected(String)
}

/// Shows the quick-add field for the Command Palette. A palette command has no text input of its
/// own, so the planner opens a small panel; tests replace it.
@MainActor
protocol QuickAddPresenting: AnyObject {
  /// Shows the field. `submit` returns whether the text was kept.
  func present(
    _ kind: QuickAddKind,
    submit: @escaping @MainActor (_ text: String, _ target: QuickAddTarget) -> QuickAddOutcome)

  /// Closes the field if it is open. Safe to call at any time.
  func dismiss()
}

extension PlannerError {
  /// What the user is told. Never contains a path or the input.
  var message: String {
    switch self {
    case .empty: L10n.string("Type something first.")
    case .tooLong: L10n.string("That is too long.")
    case .limitReached: L10n.string("There is no room for more items.")
    case .notFound: L10n.string("That item no longer exists.")
    case .invalidDay: L10n.string("That day can't be shown.")
    case .storageUnavailable: L10n.string("Couldn't save to the local database.")
    case .notRunning: L10n.string("Tasks & Planner is switched off.")
    }
  }
}

/// The text of a dragged task. Only this process can read it (see `TaskDragItem`), and anything
/// else that arrives as text is ignored.
enum TaskDragPayload {
  static let prefix = "notchhub.task:"

  static func encode(_ id: UUID) -> String {
    prefix + id.uuidString
  }

  static func decode(_ text: String) -> UUID? {
    guard text.hasPrefix(prefix) else { return nil }
    return UUID(uuidString: String(text.dropFirst(prefix.count)))
  }
}
