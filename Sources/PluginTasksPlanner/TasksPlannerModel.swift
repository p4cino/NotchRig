import Foundation
import NotchPluginSDK
import Observation

/// Tasks, notes and the week around them.
///
/// **Nothing runs while the planner is not on screen.** `start()` only registers two commands. The
/// database opens when something first needs it. EventKit is not touched at all until the user has
/// pressed Connect Calendar in the planner, which is the only thing that can prompt; from then on
/// the planner reads the authorization when it appears, and events while access is granted. While
/// the planner is visible there is one task that sleeps until the next midnight, one that waits for
/// clock, time-zone and region changes, and, once connected, one that waits for calendar changes.
/// Leaving the planner or `stop()` cancels all of them.
///
/// Every change is saved first and applied to the in-memory state afterwards, so what the user sees
/// is never ahead of what is stored.
@Observable
@MainActor
final class TasksPlannerModel {
  enum Storage: Equatable {
    case notLoaded
    case ready
    /// The database could not be opened. The user can retry; nothing is deleted or reset.
    case unavailable
  }

  /// Syncing an account posts a burst of change notifications; this turns it into one reload.
  static let changeDelay: TimeInterval = 0.5

  static let connectedKey = "calendarConnected"

  private static let privacySettings = URL(
    string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")

  private(set) var storage = Storage.notLoaded
  private(set) var tasks: [PlannerTask] = []
  private(set) var notes: [PlannerNote] = []
  /// A short message about the last action that failed, or `nil`.
  private(set) var lastError: String?
  private(set) var today: PlannerDay
  private(set) var week: PlannerWeek
  private(set) var weekOffset = 0
  /// What the user picked in the week, or `nil` for today (or the first day of another week).
  private var selection: PlannerDay?
  /// What the planner last learned about the authorization. Unknown until the user connects.
  private(set) var access = PlannerEventAccess.undetermined
  /// The user pressed Connect Calendar in the planner, so the planner may read events.
  private(set) var isCalendarConnected: Bool
  /// The events of `week`. Empty without access.
  private(set) var events: [PlannerEvent] = []

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let makeStore: @MainActor () throws -> any TaskStore
  @ObservationIgnored private let source: any PlannerEventSource
  @ObservationIgnored private let presenter: any QuickAddPresenting
  @ObservationIgnored private let environment: PlannerEnvironment
  @ObservationIgnored private var store: (any TaskStore)?
  @ObservationIgnored private var isStopped = false
  @ObservationIgnored private var isPlannerVisible = false
  @ObservationIgnored private var isRequestingAccess = false
  /// Bumped whenever a result that is still on its way would be outdated.
  @ObservationIgnored private var loadGeneration = 0
  @ObservationIgnored private var dayTimer: Task<Void, Never>?
  @ObservationIgnored private var timeObserver: Task<Void, Never>?
  @ObservationIgnored private var eventObserver: Task<Void, Never>?
  @ObservationIgnored private var loader: Task<Void, Never>?

  init(
    context: PluginContext,
    makeStore: @escaping @MainActor () throws -> any TaskStore,
    source: any PlannerEventSource,
    presenter: any QuickAddPresenting,
    environment: PlannerEnvironment
  ) {
    self.context = context
    self.makeStore = makeStore
    self.source = source
    self.presenter = presenter
    self.environment = environment
    isCalendarConnected = context.preference(Bool.self, forKey: Self.connectedKey) ?? false
    let calendar = environment.gregorian
    let today = PlannerDay(environment.now(), in: calendar)
    self.today = today
    week = PlannerWeek(containing: today, calendar: calendar)
    registerCommands()
  }

  var calendar: Calendar { environment.gregorian }
  var board: PlannerBoard { PlannerBoard(tasks: tasks, today: today) }

  /// Most recently edited first.
  var sortedNotes: [PlannerNote] {
    notes.sorted { ($1.updatedAt, $0.id.uuidString) < ($0.updatedAt, $1.id.uuidString) }
  }

  /// The day whose details are shown.
  var shownDay: PlannerDay {
    if let selection, week.contains(selection) { return selection }
    return week.contains(today) ? today : week.days[0]
  }

  /// Start of the next day, when the planner's idea of "today" ends.
  var nextDayStart: Date {
    today.interval(in: calendar).end
  }

  func events(on day: PlannerDay) -> [PlannerEvent] {
    week.events(events, on: day, calendar: calendar)
  }

  // MARK: Lifecycle

  func stop() {
    isStopped = true
    cancelWatchers()
    loadGeneration += 1
    presenter.dismiss()
    store = nil
    tasks = []
    notes = []
    events = []
  }

  /// The planner came on screen. Safe to call more than once.
  func plannerDidAppear() {
    guard !isStopped else { return }
    isPlannerVisible = true
    lastError = nil
    loadIfNeeded()
    refreshClock()
    armDayTimer()
    observeTimeChanges()
    if isCalendarConnected {
      refreshAccess()
      applyAccess()
    }
  }

  /// The planner left the screen. Cancels everything that waits.
  func plannerDidDisappear() {
    isPlannerVisible = false
    cancelWatchers()
    loadGeneration += 1
  }

  private func cancelWatchers() {
    for task in [dayTimer, timeObserver, eventObserver, loader] {
      task?.cancel()
    }
    (dayTimer, timeObserver, eventObserver, loader) = (nil, nil, nil, nil)
  }

  // MARK: Storage

  func loadIfNeeded() {
    guard storage == .notLoaded, !isStopped else { return }
    do {
      let store = try makeStore()
      let calendar = environment.gregorian
      // A damaged day would hide its task, so it is shown in the inbox until the user moves it.
      tasks = try store.loadTasks().map { task in
        var task = task
        if let day = task.scheduledDay, !day.isValid(in: calendar) {
          task.scheduledDay = nil
        }
        return task
      }
      notes = try store.loadNotes()
      self.store = store
      storage = .ready
    } catch {
      store = nil
      tasks = []
      notes = []
      storage = .unavailable
    }
  }

  func retryStorage() {
    guard storage == .unavailable else { return }
    storage = .notLoaded
    loadIfNeeded()
  }

  private func writableStore() throws -> any TaskStore {
    guard !isStopped else { throw PlannerError.notRunning }
    if storage == .unavailable {
      storage = .notLoaded
    }
    loadIfNeeded()
    guard storage == .ready, let store else { throw PlannerError.storageUnavailable }
    return store
  }

  /// Runs a store write. Any failure leaves both the store and the in-memory state unchanged.
  private func persist(_ write: () throws -> Void) throws {
    do {
      try write()
    } catch {
      throw PlannerError.storageUnavailable
    }
  }

  /// Runs a user action and keeps the reason if it fails, for the view to show. Returns whether it
  /// succeeded.
  @discardableResult
  func attempt(_ action: () throws -> Void) -> Bool {
    do {
      try action()
      lastError = nil
      return true
    } catch {
      lastError = (error as? PlannerError ?? .storageUnavailable).message
      return false
    }
  }

  /// Like `attempt`, for a form that stays open and shows why: the reason, or `nil` on success.
  func reason(of action: () throws -> Void) -> String? {
    attempt(action) ? nil : lastError
  }

  // MARK: Tasks

  @discardableResult
  func addTask(title raw: String, on day: PlannerDay? = nil) throws -> UUID {
    let title = try PlannerInput.title(raw)
    if let day, !day.isValid(in: calendar) { throw PlannerError.invalidDay }
    let store = try writableStore()
    guard tasks.count < PlannerLimits.itemCount else { throw PlannerError.limitReached }
    let task = PlannerTask(
      id: UUID(), title: title, createdAt: environment.now(), scheduledDay: day,
      completedAt: nil, position: board.endPosition(of: day))
    try persist { try store.save(task) }
    tasks.append(task)
    return task.id
  }

  /// For `TaskCapture`: the day is whichever contains `date` in the user's calendar.
  @discardableResult
  func addTask(title: String, scheduledOn date: Date?) throws -> UUID {
    let calendar = calendar
    return try addTask(title: title, on: date.map { PlannerDay($0, in: calendar) })
  }

  func rename(_ id: UUID, to raw: String) throws {
    let title = try PlannerInput.title(raw)
    try update(id) { $0.title = title }
  }

  func setDone(_ id: UUID, _ isDone: Bool) throws {
    let now = environment.now()
    try update(id) { $0.completedAt = isDone ? ($0.completedAt ?? now) : nil }
  }

  /// Puts the task on `day`, or back in the inbox for `nil`, after the tasks already there.
  func schedule(_ id: UUID, on day: PlannerDay?) throws {
    if let day, !day.isValid(in: calendar) { throw PlannerError.invalidDay }
    guard let task = tasks.first(where: { $0.id == id }) else { throw PlannerError.notFound }
    guard task.scheduledDay != day else { return }
    let position = board.endPosition(of: day)
    try update(id) {
      $0.scheduledDay = day
      $0.position = position
    }
  }

  func moveToTop(_ id: UUID) throws {
    guard let task = tasks.first(where: { $0.id == id }) else { throw PlannerError.notFound }
    let position = board.startPosition(of: task.scheduledDay)
    try update(id) { $0.position = position }
  }

  func deleteTask(_ id: UUID) throws {
    guard tasks.contains(where: { $0.id == id }) else { throw PlannerError.notFound }
    try deleteTasks([id])
  }

  /// Deletes the finished tasks that were never scheduled, which are the ones the inbox lists under
  /// Done. Finished tasks on a day stay, as a record of what was done.
  func clearDoneInbox() throws {
    try deleteTasks(Set(board.doneInbox.map(\.id)))
  }

  private func deleteTasks(_ ids: Set<UUID>) throws {
    guard !ids.isEmpty else { return }
    let store = try writableStore()
    try persist { try store.deleteTasks(ids) }
    tasks.removeAll { ids.contains($0.id) }
  }

  private func update(_ id: UUID, _ change: (inout PlannerTask) -> Void) throws {
    let store = try writableStore()
    guard let index = tasks.firstIndex(where: { $0.id == id }) else {
      throw PlannerError.notFound
    }
    var task = tasks[index]
    change(&task)
    guard task != tasks[index] else { return }
    try persist { try store.save(task) }
    tasks[index] = task
  }

  // MARK: Notes

  @discardableResult
  func addNote(text raw: String) throws -> UUID {
    let text = try PlannerInput.note(raw)
    let store = try writableStore()
    guard notes.count < PlannerLimits.itemCount else { throw PlannerError.limitReached }
    let now = environment.now()
    let note = PlannerNote(id: UUID(), text: text, createdAt: now, updatedAt: now)
    try persist { try store.save(note) }
    notes.append(note)
    return note.id
  }

  func updateNote(_ id: UUID, text raw: String) throws {
    let text = try PlannerInput.note(raw)
    let store = try writableStore()
    guard let index = notes.firstIndex(where: { $0.id == id }) else {
      throw PlannerError.notFound
    }
    guard notes[index].text != text else { return }
    var note = notes[index]
    note.text = text
    note.updatedAt = environment.now()
    try persist { try store.save(note) }
    notes[index] = note
  }

  func deleteNote(_ id: UUID) throws {
    let store = try writableStore()
    guard notes.contains(where: { $0.id == id }) else { throw PlannerError.notFound }
    try persist { try store.deleteNote(id) }
    notes.removeAll { $0.id == id }
  }

  // MARK: Quick add

  /// Opens the quick-add field for a Command Palette command. The palette has just closed, so the
  /// field opens one turn later, and not at all if the plugin was switched off meanwhile.
  func beginQuickAdd(_ kind: QuickAddKind) {
    context.run { [weak self] in
      self?.presentQuickAdd(kind)
    }
  }

  private func presentQuickAdd(_ kind: QuickAddKind) {
    guard !isStopped else { return }
    presenter.present(kind) { [weak self] text, target in
      self?.submitQuickAdd(kind, text: text, target: target)
        ?? .rejected(PlannerError.notRunning.message)
    }
  }

  /// Adds what the user typed. Used by the popover in the notch and by the Command Palette's field.
  func submitQuickAdd(_ kind: QuickAddKind, text: String, target: QuickAddTarget) -> QuickAddOutcome
  {
    do {
      switch kind {
      case .task:
        refreshClock()
        try addTask(title: text, on: day(for: target))
      case .note:
        try addNote(text: text)
      }
      lastError = nil
      return .accepted
    } catch {
      return .rejected((error as? PlannerError ?? .storageUnavailable).message)
    }
  }

  private func day(for target: QuickAddTarget) -> PlannerDay? {
    switch target {
    case .inbox: nil
    case .today: today
    case .tomorrow: today.adding(days: 1, in: calendar)
    }
  }

  private func registerCommands() {
    context.setCommands([
      PluginCommand(
        key: "add-task", title: "Add Task…", keywords: ["todo", "new", "quick", "inbox"],
        systemImage: "checklist"
      ) { [weak self] in self?.beginQuickAdd(.task) },
      PluginCommand(
        key: "add-note", title: "Add Note…", keywords: ["memo", "jot", "quick", "write"],
        systemImage: "note.text"
      ) { [weak self] in self?.beginQuickAdd(.note) },
    ])
  }

  // MARK: Week and clock

  func showWeek(offset: Int) {
    weekOffset = offset
    selection = nil
    events = []
    refreshClock()
    loadEvents()
  }

  func showPreviousWeek() { showWeek(offset: weekOffset - 1) }
  func showNextWeek() { showWeek(offset: weekOffset + 1) }
  func showThisWeek() { showWeek(offset: 0) }

  func select(_ day: PlannerDay) {
    selection = day
  }

  /// Recomputes today and the shown week from the clock.
  func refreshClock() {
    let calendar = environment.gregorian
    let newToday = PlannerDay(environment.now(), in: calendar)
    let anchor = newToday.adding(days: weekOffset * PlannerWeek.dayCount, in: calendar)
    let newWeek = PlannerWeek(containing: anchor, calendar: calendar)
    if newToday != today { today = newToday }
    if newWeek != week { week = newWeek }
  }

  /// One sleeping task, armed only while the planner is on screen: the exception to "no timers".
  private func armDayTimer() {
    dayTimer?.cancel()
    let wakeUp = nextDayStart
    dayTimer = context.run { [weak self, environment] in
      do {
        try await environment.sleep(max(0, wakeUp.timeIntervalSince(environment.now())))
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
      self?.timeDidChange()
    }
  }

  private func observeTimeChanges() {
    guard timeObserver == nil else { return }
    timeObserver = context.run { [weak self, environment] in
      await environment.observeTimeChanges { self?.timeDidChange() }
    }
  }

  /// The clock, the time zone or the region changed, or midnight passed.
  private func timeDidChange() {
    guard isPlannerVisible, !isStopped else { return }
    refreshClock()
    armDayTimer()
    loadEvents()
  }

  // MARK: Calendar events (read-only)

  /// Responds to the user pressing Connect Calendar: prompts, or opens System Settings if macOS
  /// would no longer show a prompt. The only caller of the prompt, and the first thing that touches
  /// EventKit.
  func connectCalendar() {
    guard !isStopped else { return }
    refreshAccess()
    switch access {
    case .undetermined: requestAccess()
    case .denied: Self.privacySettings.map(environment.open)
    case .granted: connectionSucceeded()
    }
  }

  private func requestAccess() {
    guard !isRequestingAccess else { return }
    isRequestingAccess = true
    context.run { [weak self, context, source] in
      // A refusal or an error shows up in `source.access`, which the user can act on.
      let isGranted = try? await context.requestAccess(to: .calendars) {
        try await source.requestAccess()
      }
      guard !Task.isCancelled, let self else { return }
      isRequestingAccess = false
      refreshAccess(granted: isGranted)
      if access == .granted {
        connectionSucceeded()
      } else {
        applyAccess()
      }
    }
  }

  /// Remembers that the user connected the calendar, so that later launches read it again without
  /// another press.
  private func connectionSucceeded() {
    isCalendarConnected = true
    // Writing fails only if the plugin was switched off meanwhile, when this no longer matters.
    try? context.setPreference(true, forKey: Self.connectedKey)
    applyAccess()
  }

  private func refreshAccess(granted: Bool? = nil) {
    access = granted == true ? .granted : source.access
  }

  /// Starts or stops reading events to match the authorization.
  private func applyAccess() {
    guard !isStopped else { return }
    if access == .granted && isCalendarConnected {
      if isPlannerVisible {
        observeCalendarChanges()
        loadEvents()
      }
    } else {
      eventObserver?.cancel()
      loader?.cancel()
      (eventObserver, loader) = (nil, nil)
      loadGeneration += 1
      events = []
    }
  }

  private func observeCalendarChanges() {
    guard eventObserver == nil else { return }
    eventObserver = context.run { [weak self, source] in
      await source.observeChanges { self?.loadEvents(after: Self.changeDelay) }
    }
  }

  private func loadEvents(after delay: TimeInterval = 0) {
    guard access == .granted, isCalendarConnected, isPlannerVisible, !isStopped else { return }
    loadGeneration += 1
    let generation = loadGeneration
    let interval = week.interval
    loader?.cancel()
    loader = context.run { [weak self, source, environment] in
      if delay > 0 {
        do {
          try await environment.sleep(delay)
        } catch {
          return
        }
      }
      let found = await source.events(in: interval)
      guard !Task.isCancelled, let self, generation == loadGeneration, isPlannerVisible else {
        return
      }
      events = found
    }
  }
}
