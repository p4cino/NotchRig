#if os(macOS)
  import EventKit
  import Foundation
  import Synchronization

  /// Reads, toggles completion on, and creates Apple Reminders through EventKit.
  ///
  /// This file is the only one that imports EventKit for reminders. It never creates an
  /// `EKEventStore` until the user explicitly connects Reminders (or previously connected and
  /// authorization is already granted). Store-change observers are coalesced and removed
  /// synchronously in `stopObserving()`, `stop()`, and `isolated deinit`.
  @MainActor
  final class EventKitReminderSource: PlannerReminderSource {
    static let defaultCoalesceDelay: Duration = .milliseconds(250)

    private let coalesceDelay: Duration
    private var _reader: ReminderStoreReader?
    private var observerToken: (any NSObjectProtocol)?
    private var coalesceTask: Task<Void, Never>?
    private var onChange: (@MainActor () -> Void)?
    private var observationGeneration: UInt64 = 0

    init(coalesceDelay: Duration = EventKitReminderSource.defaultCoalesceDelay) {
      self.coalesceDelay = coalesceDelay
    }

    isolated deinit {
      stopObserving()
    }

    var access: PlannerReminderAccess {
      switch EKEventStore.authorizationStatus(for: .reminder) {
      case .fullAccess: .granted
      case .notDetermined: .undetermined
      case .writeOnly, .denied, .restricted: .denied
      @unknown default: .denied
      }
    }

    func requestAccess() async throws -> Bool {
      try await reader().requestAccess()
    }

    func fetchReminders() async throws -> [PlannerReminder] {
      try await reader().fetchReminders()
    }

    func setCompleted(id: String, isCompleted: Bool) async throws {
      try await reader().setCompleted(id: id, isCompleted: isCompleted)
    }

    func createReminder(title: String, dueDate: Date?) async throws -> PlannerReminder {
      try await reader().createReminder(title: title, dueDate: dueDate)
    }

    func startObservingChanges(_ onChange: @escaping @MainActor () -> Void) {
      stopObserving()
      self.onChange = onChange
      let generation = observationGeneration
      observerToken = NotificationCenter.default.addObserver(
        forName: .EKEventStoreChanged,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.scheduleCoalescedChange(for: generation)
        }
      }
    }

    func stopObserving() {
      observationGeneration &+= 1
      coalesceTask?.cancel()
      coalesceTask = nil
      if let token = observerToken {
        NotificationCenter.default.removeObserver(token)
        observerToken = nil
      }
      onChange = nil
    }

    func stop() {
      stopObserving()
      if let reader = _reader {
        Task { await reader.cancelCurrentFetch() }
      }
    }

    private func reader() -> ReminderStoreReader {
      if let _reader { return _reader }
      let created = ReminderStoreReader()
      _reader = created
      return created
    }

    private func scheduleCoalescedChange(for generation: UInt64) {
      guard generation == observationGeneration, onChange != nil else { return }
      coalesceTask?.cancel()
      let delay = coalesceDelay
      coalesceTask = Task { @MainActor [weak self] in
        do {
          try await Task.sleep(for: delay, clock: .continuous)
        } catch {
          return
        }
        guard !Task.isCancelled,
          let self,
          self.observationGeneration == generation,
          let callback = self.onChange
        else { return }
        self.coalesceTask = nil
        callback()
      }
    }
  }

  /// Keeps slow EventKit queries and writes off the main actor and isolates `EKEventStore`,
  /// which is not `Sendable`, in one actor.
  private actor ReminderStoreReader {
    private let store = EKEventStore()
    private var activeFetchID: UUID?
    private var activeFetchToken: Any?
    private var activeFetchGate: FetchGate?

    func requestAccess() async throws -> Bool {
      let isGranted = try await store.requestFullAccessToReminders()
      if isGranted {
        store.reset()
      }
      return isGranted
    }

    func fetchReminders() async throws -> [PlannerReminder] {
      guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else {
        throw PlannerReminderError.accessDenied
      }
      try Task.checkCancellation()
      let gate = FetchGate()
      let fetchID = UUID()
      let predicate = store.predicateForIncompleteReminders(
        withDueDateStarting: nil, ending: nil, calendars: nil)
      defer { clearActiveFetch(id: fetchID) }
      return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          if !gate.install(continuation) {
            continuation.resume(throwing: CancellationError())
            return
          }
          let token = store.fetchReminders(matching: predicate) { @Sendable reminders in
            let mapped = (reminders ?? []).compactMap(PlannerReminder.init)
            gate.finish(.success(mapped))
          }
          if gate.isFinished {
            store.cancelFetchRequest(token)
          } else {
            activeFetchID = fetchID
            activeFetchToken = token
            activeFetchGate = gate
          }
        }
      } onCancel: {
        gate.finish(.failure(CancellationError()))
        Task { await self.cancelActiveFetch(id: fetchID) }
      }
    }

    func cancelCurrentFetch() {
      let token = activeFetchToken
      let gate = activeFetchGate
      activeFetchID = nil
      activeFetchToken = nil
      activeFetchGate = nil
      if let token {
        store.cancelFetchRequest(token)
      }
      gate?.finish(.failure(CancellationError()))
    }

    func setCompleted(id: String, isCompleted: Bool) throws {
      guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else {
        throw PlannerReminderError.accessDenied
      }
      guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else {
        throw PlannerReminderError.notFound
      }
      reminder.isCompleted = isCompleted
      reminder.completionDate = isCompleted ? Date() : nil
      do {
        try store.save(reminder, commit: true)
      } catch {
        throw PlannerReminderError.saveFailed
      }
    }

    func createReminder(title: String, dueDate: Date?) throws -> PlannerReminder {
      guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else {
        throw PlannerReminderError.accessDenied
      }
      guard let calendar = store.defaultCalendarForNewReminders() else {
        throw PlannerReminderError.saveFailed
      }
      let reminder = EKReminder(eventStore: store)
      reminder.title = title
      reminder.calendar = calendar
      if let dueDate {
        reminder.dueDateComponents = Self.dueDateComponents(for: dueDate)
      }
      do {
        try store.save(reminder, commit: true)
      } catch {
        throw PlannerReminderError.saveFailed
      }
      guard let created = PlannerReminder(reminder) else {
        throw PlannerReminderError.saveFailed
      }
      return created
    }

    private func cancelActiveFetch(id: UUID) {
      guard activeFetchID == id else { return }
      cancelCurrentFetch()
    }

    private func clearActiveFetch(id: UUID) {
      guard activeFetchID == id else { return }
      activeFetchID = nil
      activeFetchToken = nil
      activeFetchGate = nil
    }

    /// EventKit raises an Objective-C exception unless `dueDateComponents.calendar` is Gregorian.
    private static func dueDateComponents(for dueDate: Date) -> DateComponents {
      var gregorian = Calendar(identifier: .gregorian)
      gregorian.timeZone = .autoupdatingCurrent
      let parts = gregorian.dateComponents([.year, .month, .day, .hour, .minute], from: dueDate)
      var components = DateComponents()
      components.calendar = Calendar(identifier: .gregorian)
      components.timeZone = gregorian.timeZone
      components.year = parts.year
      components.month = parts.month
      components.day = parts.day
      if (parts.hour ?? 0) != 0 || (parts.minute ?? 0) != 0 {
        components.hour = parts.hour
        components.minute = parts.minute
      }
      return components
    }
  }

  /// Guarantees `fetchReminders`'s continuation resumes exactly once even if cancellation races
  /// with EventKit's completion callback.
  private final class FetchGate: Sendable {
    private struct State: Sendable {
      var finished = false
      var continuation: CheckedContinuation<[PlannerReminder], any Error>?
    }

    private let state = Mutex(State())

    var isFinished: Bool {
      state.withLock { $0.finished }
    }

    func install(_ continuation: CheckedContinuation<[PlannerReminder], any Error>) -> Bool {
      state.withLock { state in
        guard !state.finished else { return false }
        state.continuation = continuation
        return true
      }
    }

    func finish(_ result: Result<[PlannerReminder], any Error>) {
      let continuation: CheckedContinuation<[PlannerReminder], any Error>? = state.withLock {
        state in
        guard !state.finished else { return nil }
        state.finished = true
        let cont = state.continuation
        state.continuation = nil
        return cont
      }
      continuation?.resume(with: result)
    }
  }

  extension PlannerReminder {
    fileprivate init?(_ reminder: EKReminder) {
      let id = reminder.calendarItemIdentifier
      guard !id.isEmpty else { return nil }
      let dueDate = reminder.dueDateComponents.flatMap { components -> Date? in
        var normalized = components
        if normalized.calendar == nil {
          normalized.calendar = Calendar(identifier: .gregorian)
        }
        if normalized.timeZone == nil {
          normalized.timeZone = .autoupdatingCurrent
        }
        return normalized.calendar?.date(from: normalized)
      }
      self.init(
        id: id,
        title: reminder.title,
        notes: reminder.notes,
        dueDate: dueDate,
        isCompleted: reminder.isCompleted,
        listName: reminder.calendar?.title,
        priority: Int(reminder.priority)
      )
    }
  }
#endif
