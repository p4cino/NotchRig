#if os(macOS)
  import EventKit
  import Foundation

  /// Native EventKit writer isolated in an actor.
  ///
  /// The `EKEventStore` is created lazily on the first actual save (never in `start()`), and
  /// permission checks are enforced upstream by `VoiceCaptureModel` through `context.requestAccess`.
  actor EventKitVoiceStore: VoiceEventKitStore {
    private var store: EKEventStore?

    private func eventStore() -> EKEventStore {
      if let store { return store }
      let created = EKEventStore()
      store = created
      return created
    }

    func createReminder(title: String, notes: String?, dueDate: Date?) async throws {
      let status = EKEventStore.authorizationStatus(for: .reminder)
      guard status == .fullAccess else {
        throw VoiceCaptureError.remindersDenied
      }
      let ekStore = eventStore()
      ekStore.reset()
      guard let defaultList = ekStore.defaultCalendarForNewReminders() else {
        throw VoiceCaptureError.eventKitFailed(
          L10n.string("No default Reminders list is configured."))
      }
      let reminder = EKReminder(eventStore: ekStore)
      reminder.title = title
      reminder.notes = notes
      reminder.calendar = defaultList
      if let dueDate {
        reminder.dueDateComponents = Calendar.current.dateComponents(
          [.year, .month, .day, .hour, .minute], from: dueDate)
      }
      do {
        try ekStore.save(reminder, commit: true)
      } catch {
        throw VoiceCaptureError.eventKitFailed(L10n.string("Could not save reminder."))
      }
    }

    func createCalendarEvent(
      title: String,
      notes: String?,
      startDate: Date,
      endDate: Date,
      isAllDay: Bool
    ) async throws {
      let status = EKEventStore.authorizationStatus(for: .event)
      guard status == .fullAccess else {
        throw VoiceCaptureError.calendarsDenied
      }
      let ekStore = eventStore()
      ekStore.reset()
      guard let defaultCalendar = ekStore.defaultCalendarForNewEvents else {
        throw VoiceCaptureError.eventKitFailed(L10n.string("No default calendar is configured."))
      }
      let event = EKEvent(eventStore: ekStore)
      event.title = title
      event.notes = notes
      event.startDate = startDate
      event.endDate = endDate > startDate ? endDate : startDate.addingTimeInterval(1800)
      event.isAllDay = isAllDay
      event.calendar = defaultCalendar
      do {
        try ekStore.save(event, span: .thisEvent, commit: true)
      } catch {
        throw VoiceCaptureError.eventKitFailed(L10n.string("Could not save calendar event."))
      }
    }
  }
#endif
