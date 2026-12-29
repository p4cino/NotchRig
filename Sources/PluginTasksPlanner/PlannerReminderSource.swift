import Foundation

enum PlannerReminderAccess: Hashable, Sendable {
  /// macOS will show a prompt when asked.
  case undetermined
  /// Only the user can change this, in System Settings.
  case denied
  case granted
}

/// One reminder, detached from the framework it came from.
struct PlannerReminder: Identifiable, Hashable, Sendable {
  enum PriorityBucket: Hashable, Sendable {
    case none
    case low
    case medium
    case high
  }

  let id: String
  var title: String
  var notes: String?
  var dueDate: Date?
  var isCompleted: Bool
  var listName: String?
  /// RFC 5545 / EventKit priority: `0` none, `1...4` high, `5` medium, `6...9` low.
  var priority: Int

  init(
    id: String,
    title: String?,
    notes: String? = nil,
    dueDate: Date? = nil,
    isCompleted: Bool = false,
    listName: String? = nil,
    priority: Int = 0
  ) {
    self.id = id
    self.title = Self.cleanedText(title) ?? L10n.string("Untitled Reminder")
    self.notes = Self.cleanedText(notes)
    self.dueDate = dueDate
    self.isCompleted = isCompleted
    self.listName = Self.cleanedText(listName)
    self.priority = min(max(priority, 0), 9)
  }

  var priorityBucket: PriorityBucket {
    switch priority {
    case 1...4: .high
    case 5: .medium
    case 6...9: .low
    default: .none
    }
  }

  /// Open items first, then due items earliest-first, then higher priority, then title.
  var sortOrder: (Int, Int, Date, Int, String, String) {
    let priorityRank = priority == 0 ? 10 : priority
    return (
      isCompleted ? 1 : 0,
      dueDate == nil ? 1 : 0,
      dueDate ?? .distantFuture,
      priorityRank,
      title,
      id
    )
  }

  func dueDay(in calendar: Calendar) -> PlannerDay? {
    dueDate.map { PlannerDay($0, in: calendar) }
  }

  func isOverdue(relativeTo today: PlannerDay, in calendar: Calendar) -> Bool {
    guard !isCompleted, let day = dueDay(in: calendar) else { return false }
    return day < today
  }

  func dueText(relativeTo today: PlannerDay, in calendar: Calendar) -> String? {
    guard let dueDate, let day = dueDay(in: calendar) else { return nil }
    if day == today {
      return L10n.string("Today")
    }
    if day == today.adding(days: 1, in: calendar) {
      return L10n.string("Tomorrow")
    }
    return dueDate.formatted(
      Date.FormatStyle(
        date: .abbreviated, time: .omitted, locale: .autoupdatingCurrent, calendar: calendar,
        timeZone: calendar.timeZone))
  }

  private static func cleanedText(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }
}

enum PlannerReminderError: Error, Equatable, Sendable {
  case accessDenied
  case emptyTitle
  case titleTooLong
  case notFound
  case saveFailed
  case unavailable

  /// User-facing text. Never contains paths or raw framework error details.
  var message: String {
    switch self {
    case .accessDenied: L10n.string("Reminders access is off. Open System Settings to allow it.")
    case .emptyTitle: L10n.string("Type a reminder title first.")
    case .titleTooLong: L10n.string("That reminder title is too long.")
    case .notFound: L10n.string("That reminder no longer exists.")
    case .saveFailed: L10n.string("Couldn't update Reminders.")
    case .unavailable: L10n.string("Reminders isn't available.")
    }
  }
}

/// Where reminders come from: EventKit in the app, a no-op on Linux, or a mock in tests.
@MainActor
protocol PlannerReminderSource: AnyObject {
  /// Current authorization. Reading it never prompts.
  var access: PlannerReminderAccess { get }

  /// Shows the macOS prompt. Call it only through `PluginContext.requestAccess(to:using:)`, and
  /// only after the user pressed Connect Reminders.
  func requestAccess() async throws -> Bool

  /// Reads open/due reminders as pure-Swift values.
  func fetchReminders() async throws -> [PlannerReminder]

  /// Toggles completion for the reminder with `id`.
  func setCompleted(id: String, isCompleted: Bool) async throws

  /// Creates a new reminder in the default list with an optional due date.
  func createReminder(title: String, dueDate: Date?) async throws -> PlannerReminder

  /// Starts delivering coalesced external store change notifications until `stopObserving()`.
  func startObservingChanges(_ onChange: @escaping @MainActor () -> Void)

  /// Synchronously removes store change observers and drops pending callbacks.
  func stopObserving()

  /// Releases everything `stopObserving()` cannot see: an in-flight EventKit fetch keeps its
  /// `EKEventStore` alive until it is cancelled, which the host cannot do for the plugin.
  func stop()
}

extension PlannerReminderSource {
  /// Sources without an in-flight fetch have nothing more to release.
  func stop() {}
}

/// Default reminders source for Linux and callers that do not wire EventKit.
@MainActor
final class NoOpReminderSource: PlannerReminderSource {
  init() {}

  var access: PlannerReminderAccess { .undetermined }

  func requestAccess() async throws -> Bool { false }

  func fetchReminders() async throws -> [PlannerReminder] { [] }

  func setCompleted(id: String, isCompleted: Bool) async throws {
    throw PlannerReminderError.unavailable
  }

  func createReminder(title: String, dueDate: Date?) async throws -> PlannerReminder {
    throw PlannerReminderError.unavailable
  }

  func startObservingChanges(_ onChange: @escaping @MainActor () -> Void) {}

  func stopObserving() {}
}
