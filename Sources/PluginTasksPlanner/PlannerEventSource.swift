import Foundation

enum PlannerEventAccess: Hashable, Sendable {
  /// macOS will show a prompt when asked.
  case undetermined
  /// Only the user can change this, in System Settings.
  case denied
  case granted
}

/// One occurrence of a calendar event, detached from the framework it came from.
///
/// The planner only reads events. It never creates, changes or deletes one.
struct PlannerEvent: Identifiable, Hashable, Sendable {
  let id: String
  let title: String
  let start: Date
  let end: Date
  let isAllDay: Bool

  init(id: String, title: String?, start: Date, end: Date, isAllDay: Bool = false) {
    self.id = id
    self.title = title.flatMap { $0.isEmpty ? nil : $0 } ?? L10n.string("Untitled Event")
    self.start = start
    self.end = max(start, end)
    self.isAllDay = isAllDay
  }

  /// All-day events first, then by start time.
  var order: (Int, Date, Date, String) {
    (isAllDay ? 0 : 1, start, end, id)
  }
}

/// Where events come from: EventKit in the app, a mock in tests.
@MainActor
protocol PlannerEventSource: AnyObject {
  /// Current authorization. Reading it never prompts.
  var access: PlannerEventAccess { get }

  /// Shows the macOS prompt. Call it only through `PluginContext.requestAccess(to:using:)`, and
  /// only after the user pressed the connect button.
  func requestAccess() async throws -> Bool

  /// Reads the events that overlap `interval`. Declined and cancelled events are left out.
  func events(in interval: DateInterval) async -> [PlannerEvent]

  /// Calls `onChange` whenever events may have changed, until the surrounding task is cancelled.
  func observeChanges(_ onChange: @escaping @MainActor () -> Void) async
}

extension PlannerEvent {
  /// The start time as the user's locale writes it, or `nil` for an all-day event.
  func timeText(in calendar: Calendar) -> String? {
    guard !isAllDay else { return nil }
    return start.formatted(
      Date.FormatStyle(
        date: .omitted, time: .shortened, locale: .autoupdatingCurrent, calendar: calendar,
        timeZone: calendar.timeZone))
  }
}
