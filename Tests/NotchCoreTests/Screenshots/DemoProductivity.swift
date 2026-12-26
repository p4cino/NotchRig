#if os(macOS)
  import Foundation

  @testable import PluginBookmarks
  @testable import PluginTasksPlanner

  /// Invented data for the everyday plugins that keep something of the user's: bookmarks, tasks
  /// and the events next to them.
  enum DemoProductivity {
    /// A library the way a few weeks of use leaves it.
    static func bookmarks() throws -> BookmarkLibrary {
      var library = BookmarkLibrary()
      let reading = try library.addFolder(named: "Reading", id: UUID())
      let work = try library.addFolder(named: "Work", id: UUID())
      let now = Date()

      func save(
        _ url: String, _ title: String, folder: BookmarkFolder? = nil, tags: [String] = [],
        note: String = "", ago hours: Double
      ) throws {
        let saved = Date(timeIntervalSinceNow: -hours * 3_600)
        let outcome = try library.save(
          BookmarkURL.validate(url), title: title, now: saved, id: UUID())
        try library.update(
          outcome.bookmark.id,
          with: BookmarkEdit(
            title: outcome.bookmark.title, folderID: folder?.id, tags: tags, note: note),
          now: saved)
      }

      try save(
        "https://www.swift.org/blog/", "Swift.org Blog", folder: reading, tags: ["swift"],
        ago: 80)
      try save(
        "https://developer.apple.com/documentation/swiftui", "SwiftUI | Apple Developer",
        folder: work, tags: ["swift", "ui"], note: "Check the new glass effect APIs", ago: 52)
      try save(
        "https://www.hackingwithswift.com/", "Hacking with Swift", folder: reading,
        tags: ["swift", "learning"], ago: 30)
      try save(
        "https://github.com/p4cino/cmw-ai-apple", "p4cino/cmw-ai-apple", folder: work,
        tags: ["notch"], ago: 6)
      try save(
        "https://open-meteo.com/en/docs", "Open-Meteo Weather Forecast API", tags: ["api"],
        ago: 1.5)
      _ = now
      return library
    }

    /// A week of tasks: some in the inbox, some on a day, one done.
    static func tasks(calendar: Calendar = .current) -> [PlannerTask] {
      let gregorian = PlannerEnvironment.gregorian(like: calendar)
      let today = Date()
      func day(_ offset: Int) -> PlannerDay {
        let date = gregorian.date(byAdding: .day, value: offset, to: today) ?? today
        return PlannerDay(date, in: gregorian)
      }
      var position = 0.0
      func task(_ title: String, on day: PlannerDay? = nil, done: Bool = false) -> PlannerTask {
        position += 1
        return PlannerTask(
          id: UUID(), title: title, createdAt: today.addingTimeInterval(-86_400 * 2),
          scheduledDay: day, completedAt: done ? today.addingTimeInterval(-3_600) : nil,
          position: position)
      }
      return [
        task("Reply to the design review"),
        task("Book flights for the conference"),
        task("Renew the domain"),
        task("Prepare the release notes", on: day(0)),
        task("Review the open pull requests", on: day(0)),
        task("Write the retro agenda", on: day(1)),
        task("Pay the invoice", on: day(2)),
        task("Send the weekly report", on: day(0), done: true),
      ]
    }

    static func notes() -> [PlannerNote] {
      let now = Date()
      return [
        PlannerNote(
          id: UUID(), text: "Ask about the Process Tap permission wording.",
          createdAt: now.addingTimeInterval(-7_200), updatedAt: now.addingTimeInterval(-7_200))
      ]
    }

    /// Meetings over the next days, so each day of the planner has something in it.
    static func events(calendar: Calendar = .current) -> [PlannerEvent] {
      let today = Date()
      func event(_ id: String, _ title: String, day: Int, hour: Int, minutes: Int = 45)
        -> PlannerEvent
      {
        let base = calendar.date(byAdding: .day, value: day, to: today) ?? today
        let start =
          calendar.date(bySettingHour: hour, minute: 0, second: 0, of: base) ?? base
        return PlannerEvent(
          id: id, title: title, start: start,
          end: start.addingTimeInterval(TimeInterval(minutes * 60)))
      }
      return [
        event("e1", "Daily stand-up", day: 0, hour: 9, minutes: 15),
        event("e2", "Design review", day: 0, hour: 14),
        event("e3", "1:1 with Anna", day: 1, hour: 11, minutes: 30),
        event("e4", "Sprint planning", day: 2, hour: 10, minutes: 90),
        event("e5", "Release sync", day: 3, hour: 16),
      ]
    }
  }
#endif
