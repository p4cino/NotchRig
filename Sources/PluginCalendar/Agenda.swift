import Foundation

/// Which meetings matter at one moment, and when that answer changes next.
struct Agenda: Hashable, Sendable {
  /// The moment this agenda describes. It stays accurate until `nextTransition`.
  let date: Date
  /// The meeting in progress that can be joined. If several overlap, the one that started last.
  let current: CalendarEvent?
  /// The next event to start, whether or not it can be joined.
  let upcoming: CalendarEvent?
  /// The next event to start that has a join link.
  let nextJoinable: CalendarEvent?
  /// `upcoming` starts within the lead time.
  let isUpcomingImminent: Bool
  /// The next time an event enters its lead time, starts or ends.
  let nextTransition: Date?

  /// All-day events are never meetings.
  init(events: [CalendarEvent], at date: Date, leadTime: TimeInterval) {
    let timed = events.filter { !$0.isAllDay }
    let future = timed.filter { $0.start > date }.sorted { Self.order($0) < Self.order($1) }

    self.date = date
    current =
      timed
      .filter { $0.link != nil && $0.start <= date && $0.end > date }
      .max { ($0.start, $0.id) < ($1.start, $1.id) }
    upcoming = future.first
    nextJoinable = future.first { $0.link != nil }
    isUpcomingImminent = future.first.map { $0.start - leadTime <= date } ?? false
    nextTransition =
      timed
      .flatMap { [$0.start - leadTime, $0.start, $0.end] }
      .filter { $0 > date }
      .min()
  }

  /// The one meeting to put first: about to start, else in progress, else whatever comes next.
  var featured: CalendarEvent? {
    isUpcomingImminent ? upcoming : current ?? upcoming
  }

  /// Of events that start together, the one that can be joined comes first.
  private static func order(_ event: CalendarEvent) -> (Date, Int, Date, String) {
    (event.start, event.link == nil ? 1 : 0, event.end, event.id)
  }
}
