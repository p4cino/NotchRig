#if os(macOS)
  import AppKit
  import EventKit

  /// Reads the user's calendars through EventKit, and nothing else.
  ///
  /// This file is the only one that imports EventKit. It never saves, changes or removes an event,
  /// and never touches Reminders. The event store is created on first use, which is after the user
  /// pressed Connect Calendar or after access was already granted.
  @MainActor
  final class EventKitPlannerSource: PlannerEventSource {
    private lazy var reader = EventStoreReader()

    var access: PlannerEventAccess {
      switch EKEventStore.authorizationStatus(for: .event) {
      case .fullAccess: .granted
      case .notDetermined: .undetermined
      // Notch Hub only reads. Write-only access can only come from System Settings, so send the
      // user there instead of looping on a prompt macOS will not show.
      case .writeOnly, .denied, .restricted: .denied
      @unknown default: .denied
      }
    }

    func requestAccess() async throws -> Bool {
      try await reader.requestAccess()
    }

    func events(in interval: DateInterval) async -> [PlannerEvent] {
      await reader.events(in: interval)
    }

    nonisolated func observeChanges(_ onChange: @escaping @MainActor () -> Void) async {
      let changes = NotificationCenter.default.notifications(named: .EKEventStoreChanged).map {
        _ in
      }
      for await _ in changes {
        guard !Task.isCancelled else { return }
        await onChange()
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

    func events(in interval: DateInterval) -> [PlannerEvent] {
      let predicate = store.predicateForEvents(
        withStart: interval.start, end: interval.end, calendars: nil)
      return store.events(matching: predicate).compactMap(PlannerEvent.init)
    }
  }

  extension PlannerEvent {
    /// Returns `nil` for an event that was deleted while it was being read, was declined by the
    /// user or was cancelled by its organizer.
    fileprivate init?(_ event: EKEvent) {
      guard
        let start: Date = event.startDate,
        let end: Date = event.endDate,
        event.status != .canceled,
        !(event.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined }
          ?? false)
      else { return nil }
      self.init(
        id:
          "\(event.eventIdentifier ?? event.calendarItemIdentifier)@\(start.timeIntervalSinceReferenceDate)",
        title: event.title, start: start, end: end, isAllDay: event.isAllDay)
    }
  }
#endif
