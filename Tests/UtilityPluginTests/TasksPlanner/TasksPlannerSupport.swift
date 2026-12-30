import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginTasksPlanner

// MARK: Dates

extension Calendar {
  /// A Gregorian calendar for tests, with the week rules and time zone chosen by the test.
  static func planner(_ timeZone: String = "UTC", firstWeekday: Int = 1) -> Self {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: timeZone) ?? .gmt
    calendar.firstWeekday = firstWeekday
    calendar.minimumDaysInFirstWeek = 1
    return calendar
  }

  func moment(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
    let parts = DateComponents(
      year: year, month: month, day: day, hour: hour, minute: minute)
    return date(from: parts) ?? .distantPast
  }
}

extension PlannerDay {
  init(_ year: Int, _ month: Int, _ day: Int) {
    self.init(year: year, month: month, day: day)
  }
}

// MARK: Clock

/// Whether a duration computed from dates equals `expected`, allowing for rounding of the dates.
func near(_ value: TimeInterval?, _ expected: TimeInterval) -> Bool {
  value.map { abs($0 - expected) < 0.001 } ?? false
}

/// A clock that the test sets and advances. It wakes sleepers only when advanced, and calls the
/// observers of time changes only when told to.
@MainActor
final class PlannerTestClock {
  private struct Sleeper {
    let deadline: Date
    let continuation: CheckedContinuation<Void, any Error>
  }

  var calendar: Calendar
  private(set) var now: Date
  private var sleepers: [UUID: Sleeper] = [:]
  private var timeObservers: [UUID: @MainActor () -> Void] = [:]
  private(set) var slept: [TimeInterval] = []

  var sleeperCount: Int { sleepers.count }
  var timeObserverCount: Int { timeObservers.count }

  init(_ now: Date, calendar: Calendar) {
    self.now = now
    self.calendar = calendar
  }

  func advance(by interval: TimeInterval) async {
    await settle()
    now += interval
    for (id, sleeper) in sleepers where sleeper.deadline <= now {
      sleepers[id] = nil
      sleeper.continuation.resume()
    }
    await settle()
  }

  /// Moves the wall clock without waking anyone, as when the user sets the time.
  func jump(to date: Date) {
    now = date
  }

  func fireTimeChange() async {
    for onChange in timeObservers.values {
      onChange()
    }
    await settle()
  }

  func sleep(_ interval: TimeInterval) async throws {
    let id = UUID()
    let deadline = now + interval
    slept.append(interval)
    try await withTaskCancellationHandler {
      try Task.checkCancellation()
      try await withCheckedThrowingContinuation {
        sleepers[id] = Sleeper(deadline: deadline, continuation: $0)
      }
    } onCancel: {
      Task { @MainActor in
        self.sleepers.removeValue(forKey: id)?.continuation.resume(throwing: CancellationError())
      }
    }
  }

  func observeTimeChanges(_ onChange: @escaping @MainActor () -> Void) async {
    let id = UUID()
    timeObservers[id] = onChange
    let (stream, _) = AsyncStream.makeStream(of: Never.self)
    // Ends when the surrounding task is cancelled.
    for await _ in stream {}
    timeObservers[id] = nil
  }

  func environment(opening open: @escaping @MainActor @Sendable (URL) -> Void) -> PlannerEnvironment
  {
    PlannerEnvironment(
      calendar: { self.calendar },
      now: { self.now },
      sleep: { try await self.sleep($0) },
      observeTimeChanges: { await self.observeTimeChanges($0) },
      open: open
    )
  }
}

// MARK: Fakes

struct FakeStoreFailure: Error {}

/// Tasks and notes in memory. Counts what the model asks of it, and can be made to fail.
@MainActor
final class FakeTaskStore: TaskStore {
  private(set) var tasks: [UUID: PlannerTask] = [:]
  private(set) var notes: [UUID: PlannerNote] = [:]
  private(set) var saves = 0
  var failsWrites = false
  var failsLoads = false

  init(tasks: [PlannerTask] = [], notes: [PlannerNote] = []) {
    self.tasks = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
    self.notes = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0) })
  }

  func loadTasks() throws -> [PlannerTask] {
    if failsLoads { throw FakeStoreFailure() }
    return Array(tasks.values)
  }

  func loadNotes() throws -> [PlannerNote] {
    if failsLoads { throw FakeStoreFailure() }
    return Array(notes.values)
  }

  func save(_ task: PlannerTask) throws {
    if failsWrites { throw FakeStoreFailure() }
    saves += 1
    tasks[task.id] = task
  }

  func deleteTasks(_ ids: Set<UUID>) throws {
    if failsWrites { throw FakeStoreFailure() }
    for id in ids {
      tasks[id] = nil
    }
  }

  func save(_ note: PlannerNote) throws {
    if failsWrites { throw FakeStoreFailure() }
    saves += 1
    notes[note.id] = note
  }

  func deleteNote(_ id: UUID) throws {
    if failsWrites { throw FakeStoreFailure() }
    notes[id] = nil
  }
}

/// A calendar database controlled by a test. It records everything the plugin asks of it.
@MainActor
final class MockPlannerEventSource: PlannerEventSource {
  var access: PlannerEventAccess {
    accessReads += 1
    return storedAccess
  }
  var storedAccess: PlannerEventAccess
  var answersPrompt: @MainActor () async throws -> Bool = { true }
  var stored: [PlannerEvent] = []
  /// Runs while events are being read, after the intervals were recorded.
  var duringRead: @MainActor () async -> Void = {}

  private(set) var accessReads = 0
  private(set) var prompts = 0
  private(set) var reads: [DateInterval] = []
  private(set) var observers: [UUID: @MainActor () -> Void] = [:]

  /// Anything that happened to the calendar database.
  var touched: Bool { accessReads > 0 || prompts > 0 || !reads.isEmpty || !observers.isEmpty }

  init(access: PlannerEventAccess = .undetermined) {
    storedAccess = access
  }

  func requestAccess() async throws -> Bool {
    prompts += 1
    let isGranted = try await answersPrompt()
    storedAccess = isGranted ? .granted : .denied
    return isGranted
  }

  func events(in interval: DateInterval) async -> [PlannerEvent] {
    reads.append(interval)
    let result = stored
    await duringRead()
    return result
  }

  func observeChanges(_ onChange: @escaping @MainActor () -> Void) async {
    let id = UUID()
    observers[id] = onChange
    let (stream, _) = AsyncStream.makeStream(of: Never.self)
    for await _ in stream {}
    observers[id] = nil
  }

  func postChange() {
    for onChange in observers.values {
      onChange()
    }
  }
}

/// A reminders database controlled by a test. It records everything the plugin asks of it.
@MainActor
final class MockPlannerReminderSource: PlannerReminderSource {
  var access: PlannerReminderAccess {
    accessReads += 1
    return storedAccess
  }
  var storedAccess: PlannerReminderAccess
  var answersPrompt: @MainActor () async throws -> Bool = { true }
  var stored: [PlannerReminder] = []
  var fetchError: (any Error)?
  var setCompletedError: (any Error)?
  var createError: (any Error)?
  /// Runs while reminders are being fetched, after the fetch count was incremented.
  var duringFetch: @MainActor () async -> Void = {}
  /// Runs during `setCompleted` before mutating `stored`.
  var duringSetCompleted: @MainActor () async -> Void = {}
  /// Runs during `createReminder` before mutating `stored`.
  var duringCreate: @MainActor () async -> Void = {}

  private(set) var accessReads = 0
  private(set) var prompts = 0
  private(set) var fetches = 0
  private(set) var completedUpdates: [(id: String, isCompleted: Bool)] = []
  private(set) var createdRequests: [(title: String, dueDate: Date?)] = []
  private(set) var startObservingCalls = 0
  private(set) var stopObservingCalls = 0
  private(set) var isObserving = false
  private var onChange: (@MainActor () -> Void)?

  var touched: Bool {
    accessReads > 0 || prompts > 0 || fetches > 0 || !completedUpdates.isEmpty
      || !createdRequests.isEmpty || startObservingCalls > 0 || stopObservingCalls > 0
  }

  init(access: PlannerReminderAccess = .undetermined) {
    storedAccess = access
  }

  func requestAccess() async throws -> Bool {
    prompts += 1
    let isGranted = try await answersPrompt()
    storedAccess = isGranted ? .granted : .denied
    return isGranted
  }

  func fetchReminders() async throws -> [PlannerReminder] {
    fetches += 1
    let snapshot = stored
    let error = fetchError
    await duringFetch()
    if let error { throw error }
    return snapshot
  }

  func setCompleted(id: String, isCompleted: Bool) async throws {
    completedUpdates.append((id: id, isCompleted: isCompleted))
    let error = setCompletedError
    await duringSetCompleted()
    if let error { throw error }
    guard let index = stored.firstIndex(where: { $0.id == id }) else {
      throw PlannerReminderError.notFound
    }
    stored[index].isCompleted = isCompleted
  }

  func createReminder(title: String, dueDate: Date?) async throws -> PlannerReminder {
    createdRequests.append((title: title, dueDate: dueDate))
    let error = createError
    await duringCreate()
    if let error { throw error }
    let created = PlannerReminder(
      id: "rem-\(createdRequests.count)",
      title: title,
      dueDate: dueDate,
      isCompleted: false,
      listName: "Reminders",
      priority: 0
    )
    stored.append(created)
    return created
  }

  func startObservingChanges(_ onChange: @escaping @MainActor () -> Void) {
    startObservingCalls += 1
    isObserving = true
    self.onChange = onChange
  }

  func stopObserving() {
    stopObservingCalls += 1
    isObserving = false
    onChange = nil
  }

  func postChange() {
    onChange?()
  }

  /// Delivers a stale callback even after `stopObserving()` to verify late-callback guards.
  func fireCallback(_ callback: @MainActor () -> Void) {
    callback()
  }
}

@MainActor
final class FakeQuickAddPresenter: QuickAddPresenting {
  typealias Submit = @MainActor (String, QuickAddTarget) -> QuickAddOutcome

  private(set) var presented: [QuickAddKind] = []
  private(set) var dismissals = 0
  private(set) var submit: Submit?

  func present(_ kind: QuickAddKind, submit: @escaping Submit) {
    presented.append(kind)
    self.submit = submit
  }

  func dismiss() {
    dismissals += 1
  }
}

// MARK: Fixture

/// One planner plugin registered with a hub, with every outside service replaced.
@MainActor
final class PlannerFixture {
  let clock: PlannerTestClock
  /// The preferences of every plugin, which outlive one start of the plugin as they do in the app.
  let preferences = InMemoryStore()
  let hub: NotchRig
  let store: FakeTaskStore
  let source: MockPlannerEventSource
  let reminderSource: MockPlannerReminderSource
  let presenter = FakeQuickAddPresenter()
  private(set) var pluginsCreated = 0
  private(set) var storesOpened = 0
  private(set) var opened: [URL] = []
  /// Makes the next opening of the store fail.
  var storeOpenFails = false

  var id: PluginID { TasksPlannerPlugin.manifest.id }

  init(
    now: Date? = nil,
    calendar: Calendar = .planner(firstWeekday: 2),
    access: PlannerEventAccess = .undetermined,
    /// Whether the user has already pressed Connect Calendar in an earlier session. Defaults to
    /// whether access is granted, so that tests of loading events need not press the button.
    connected: Bool? = nil,
    reminderAccess: PlannerReminderAccess = .undetermined,
    remindersConnected: Bool? = nil,
    store: FakeTaskStore = FakeTaskStore()
  ) {
    self.clock = PlannerTestClock(now ?? calendar.moment(2026, 1, 14, 12), calendar: calendar)
    self.store = store
    self.source = MockPlannerEventSource(access: access)
    self.reminderSource = MockPlannerReminderSource(access: reminderAccess)
    hub = NotchRig(store: preferences)
    if connected ?? (access == .granted) {
      try? preferences.setValue(
        true, forKey: "plugin.\(TasksPlannerPlugin.manifest.id).\(TasksPlannerModel.connectedKey)")
    }
    if remindersConnected ?? (reminderAccess == .granted) {
      try? preferences.setValue(
        true,
        forKey:
          "plugin.\(TasksPlannerPlugin.manifest.id).\(TasksPlannerModel.remindersConnectedKey)")
    }
  }

  private var isDisabled = false

  /// Registers the plugin, which starts it unless the user switched it off.
  func register() throws {
    let environment = clock.environment { [weak self] in self?.opened.append($0) }
    try hub.plugins.register(TasksPlannerPlugin.self) { [self] in
      pluginsCreated += 1
      return TasksPlannerPlugin(
        makeStore: { [self] in
          if storeOpenFails { throw FakeStoreFailure() }
          storesOpened += 1
          return store
        },
        source: source, reminderSource: reminderSource, presenter: presenter,
        environment: environment)
    }
    if !isDisabled {
      hub.plugins.setEnabled(true, for: id)
    }
  }

  func disable() throws {
    isDisabled = true
    hub.settings.values = try JSONDecoder().decode(
      NotchSettings.Values.self, from: Data(#"{"pluginOverrides": {"\#(id)": false}}"#.utf8))
  }

  var plugin: TasksPlannerPlugin? { hub.plugins.activePlugin(id) as? TasksPlannerPlugin }

  func model() throws -> TasksPlannerModel {
    let plugin = try #require(plugin)
    return try #require(plugin.model)
  }

  /// Starts the plugin and shows the planner, as the notch does when the tab opens.
  @discardableResult
  func appear() async throws -> TasksPlannerModel {
    if plugin == nil { try register() }
    let model = try model()
    model.plannerDidAppear()
    await settle()
    return model
  }

  var commandKeys: Set<String> { Set(hub.commands.search("").map(\.id.key)) }

  func perform(_ query: String) throws {
    let command = try #require(hub.commands.search(query).first)
    #expect(hub.commands.perform(command.id))
  }
}

extension PlannerTask {
  static func stub(
    _ title: String, day: PlannerDay? = nil, done: Date? = nil, position: Double = 1,
    created: Date = Date(timeIntervalSinceReferenceDate: 0)
  ) -> Self {
    Self(
      id: UUID(), title: title, createdAt: created, scheduledDay: day, completedAt: done,
      position: position)
  }
}

extension PlannerEvent {
  static func stub(
    _ title: String, from start: Date, to end: Date, isAllDay: Bool = false
  ) -> Self {
    Self(
      id: "\(title)@\(start.timeIntervalSinceReferenceDate)", title: title, start: start, end: end,
      isAllDay: isAllDay)
  }
}
