import Foundation

struct PlannerTask: Identifiable, Hashable, Sendable {
  let id: UUID
  var title: String
  let createdAt: Date
  /// `nil` while the task is in the inbox.
  var scheduledDay: PlannerDay?
  var completedAt: Date?
  /// Orders the tasks of one bucket (the inbox or a day). Fractions allow moving without renumbering.
  var position: Double

  var isDone: Bool { completedAt != nil }
}

struct PlannerNote: Identifiable, Hashable, Sendable {
  let id: UUID
  var text: String
  let createdAt: Date
  var updatedAt: Date
}

/// How much one person may store. It bounds what a misbehaving caller could write.
enum PlannerLimits {
  static let titleLength = 500
  static let noteLength = 10_000
  static let itemCount = 10_000
  /// Input longer than this many UTF-8 bytes is refused before it is measured in characters.
  static let titleBytes = titleLength * 4 + 1_000
  static let noteBytes = noteLength * 4 + 1_000
  /// Days outside these years are refused: they could never be shown.
  static let years = 1900...2200
}

enum PlannerError: Error, Equatable {
  case empty
  case tooLong
  case limitReached
  case notFound
  /// A day that does not exist, or is too far away to be shown.
  case invalidDay
  /// The task database could not be opened or written. The detail is never shown, because it can
  /// contain a path.
  case storageUnavailable
  case notRunning
}

/// Validation shared by the views, the Command Palette and `TaskCapture`.
enum PlannerInput {
  /// A task title is one line: line breaks become spaces.
  static func title(_ raw: String) throws(PlannerError) -> String {
    guard raw.utf8.count <= PlannerLimits.titleBytes else { throw .tooLong }
    let single = raw.split(whereSeparator: \.isNewline).joined(separator: " ")
    let title = single.trimmingCharacters(in: .whitespaces)
    guard !title.isEmpty else { throw .empty }
    guard title.count <= PlannerLimits.titleLength else { throw .tooLong }
    return title
  }

  static func note(_ raw: String) throws(PlannerError) -> String {
    guard raw.utf8.count <= PlannerLimits.noteBytes else { throw .tooLong }
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { throw .empty }
    guard text.count <= PlannerLimits.noteLength else { throw .tooLong }
    return text
  }
}

/// What the tasks look like on one day, derived from the tasks and today's date.
///
/// Pure, so the rules of the inbox, the days and the overdue list are tested without a store.
struct PlannerBoard: Sendable {
  let tasks: [PlannerTask]
  let today: PlannerDay

  /// Open tasks that are not scheduled.
  var inbox: [PlannerTask] {
    tasks.filter { !$0.isDone && $0.scheduledDay == nil }.sorted(by: Self.inOrder)
  }

  /// Open tasks scheduled before today, oldest day first.
  var overdue: [PlannerTask] {
    tasks.filter { !$0.isDone && ($0.scheduledDay.map { $0 < today } ?? false) }
      .sorted { ($0.scheduledDay ?? today, $0.position) < ($1.scheduledDay ?? today, $1.position) }
  }

  /// Finished tasks that were never scheduled, newest first.
  var doneInbox: [PlannerTask] {
    tasks.filter { $0.isDone && $0.scheduledDay == nil }.sorted(by: Self.newestDoneFirst)
  }

  /// Open tasks in their order, then finished ones, newest first.
  func tasks(on day: PlannerDay) -> [PlannerTask] {
    let all = tasks.filter { $0.scheduledDay == day }
    return all.filter { !$0.isDone }.sorted(by: Self.inOrder)
      + all.filter(\.isDone).sorted(by: Self.newestDoneFirst)
  }

  func openCount(on day: PlannerDay) -> Int {
    tasks.count { !$0.isDone && $0.scheduledDay == day }
  }

  /// The position after the last task of a bucket.
  func endPosition(of day: PlannerDay?) -> Double {
    (tasks.filter { $0.scheduledDay == day }.map(\.position).max() ?? 0) + 1
  }

  /// The position before the first task of a bucket.
  func startPosition(of day: PlannerDay?) -> Double {
    (tasks.filter { $0.scheduledDay == day }.map(\.position).min() ?? 1) - 1
  }

  private static func inOrder(_ lhs: PlannerTask, _ rhs: PlannerTask) -> Bool {
    (lhs.position, lhs.createdAt, lhs.id.uuidString) < (
      rhs.position, rhs.createdAt, rhs.id.uuidString
    )
  }

  private static func newestDoneFirst(_ lhs: PlannerTask, _ rhs: PlannerTask) -> Bool {
    let (left, right) = (lhs.completedAt ?? .distantPast, rhs.completedAt ?? .distantPast)
    return (right, lhs.id.uuidString) < (left, rhs.id.uuidString)
  }
}
