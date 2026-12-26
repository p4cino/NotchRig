#if canImport(EventKit)
  import AppKit
  import EventKit

  extension CalendarPlugin {
    public convenience init() {
      self.init(source: EventKitSource(), environment: .system)
    }
  }

  extension CalendarEnvironment {
    static let system = Self(
      calendar: .autoupdatingCurrent,
      now: { Date() },
      sleep: { try await Task.sleep(for: .seconds($0), clock: .continuous) },
      open: { NSWorkspace.shared.open($0) }
    )
  }

  /// Reads the user's calendars through EventKit.
  @MainActor
  final class EventKitSource: CalendarEventSource {
    /// Opens the calendar database, so it is created only once access is requested or granted.
    private lazy var reader = EventStoreReader()

    var access: CalendarAccess {
      switch EKEventStore.authorizationStatus(for: .event) {
      case .fullAccess: .granted
      case .notDetermined: .undetermined
      // Notch Hub only reads calendars; write-only access can only come from System Settings, so
      // send the user there instead of looping on a prompt macOS will not show.
      case .writeOnly, .denied, .restricted: .denied
      @unknown default: .denied
      }
    }

    func requestAccess() async throws -> Bool {
      try await reader.requestAccess()
    }

    func snapshot(of interval: DateInterval, syncing: Bool) async -> CalendarSnapshot {
      await reader.snapshot(of: interval, syncing: syncing)
    }

    /// A new clock or time zone moves events to other days, so both count as changes.
    nonisolated func observeChanges(_ onChange: @escaping @MainActor () -> Void) async {
      let names: [Notification.Name] = [
        .EKEventStoreChanged, .NSSystemClockDidChange, .NSSystemTimeZoneDidChange,
      ]
      await withTaskGroup(of: Void.self) { group in
        for name in names {
          group.addTask {
            let changes = NotificationCenter.default.notifications(named: name).map { _ in }
            for await _ in changes {
              guard !Task.isCancelled else { return }
              await onChange()
            }
          }
        }
      }
    }
  }

  /// Keeps slow database queries off the main actor and `EKEventStore`, which is not `Sendable`,
  /// in one place.
  private actor EventStoreReader {
    private let store = EKEventStore()

    func requestAccess() async throws -> Bool {
      let isGranted: Bool = try await withCheckedThrowingContinuation { continuation in
        // `@Sendable` because EventKit calls back on its own queue, not on this actor.
        store.requestFullAccessToEvents { @Sendable isGranted, error in
          if let error {
            continuation.resume(throwing: error)
          } else {
            continuation.resume(returning: isGranted)
          }
        }
      }
      if isGranted {
        store.reset()
      }
      return isGranted
    }

    func snapshot(of interval: DateInterval, syncing: Bool) -> CalendarSnapshot {
      if syncing {
        store.refreshSourcesIfNecessary()
      }
      let predicate = store.predicateForEvents(
        withStart: interval.start, end: interval.end, calendars: nil)
      return CalendarSnapshot(
        calendars: store.calendars(for: .event)
          .map(CalendarInfo.init)
          .sorted { ($0.account, $0.title, $0.id) < ($1.account, $1.title, $1.id) },
        events: store.events(matching: predicate).compactMap(CalendarEvent.init)
      )
    }
  }

  extension CalendarInfo {
    fileprivate init(_ calendar: EKCalendar) {
      self.init(
        id: calendar.calendarIdentifier,
        title: calendar.title,
        account: calendar.source?.title ?? "",
        color: calendar.cgColor.flatMap(Color.init)
      )
    }
  }

  extension CalendarInfo.Color {
    fileprivate init?(_ color: CGColor) {
      guard
        let space = CGColorSpace(name: CGColorSpace.sRGB),
        let components = color.converted(to: space, intent: .defaultIntent, options: nil)?
          .components,
        components.count >= 3
      else { return nil }
      self.init(red: components[0], green: components[1], blue: components[2])
    }
  }

  extension CalendarEvent {
    /// Returns `nil` for an event that was deleted while it was being read.
    fileprivate init?(_ event: EKEvent) {
      guard
        let calendar = event.calendar,
        let start: Date = event.startDate,
        let end: Date = event.endDate
      else { return nil }
      let isDeclined =
        event.attendees?.contains {
          $0.isCurrentUser && $0.participantStatus == .declined
        } ?? false
      self.init(
        seriesID: event.eventIdentifier ?? event.calendarItemIdentifier,
        title: event.title,
        calendarID: calendar.calendarIdentifier,
        start: start,
        end: end,
        isAllDay: event.isAllDay,
        isDismissed: isDeclined || event.status == .canceled,
        link: MeetingLinkParser.link(url: event.url, location: event.location, notes: event.notes)
      )
    }
  }
#endif
