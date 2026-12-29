import Foundation
import NotchPluginSDK
import Observation

/// Keeps the agenda current and shows the relevant meetings in the notch.
///
/// Nothing polls. While access is granted there is one observer of calendar changes and one task
/// that sleeps until the agenda changes next, or until midnight. Without access there is neither.
@Observable
@MainActor
final class CalendarModel {
  static let preferencesKey = "preferences"
  /// Syncing an account posts a burst of change notifications; this turns it into one reload.
  static let changeDelay: TimeInterval = 0.5

  private static let privacySettings = URL(
    string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")

  private(set) var access: CalendarAccess
  private(set) var calendars: [CalendarInfo] = []
  private(set) var agenda: Agenda
  private(set) var days: [DaySchedule] = []
  var preferences: CalendarPreferences {
    didSet {
      if preferences != oldValue {
        savePreferences()
        updateAgenda()
      }
    }
  }

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let source: any CalendarEventSource
  @ObservationIgnored private let environment: CalendarEnvironment
  /// Every event of `week`, including those of hidden calendars. `nil` until the first load.
  @ObservationIgnored private var events: [CalendarEvent]?
  @ObservationIgnored private var week: DateInterval
  @ObservationIgnored private var observer: Task<Void, Never>?
  @ObservationIgnored private var loader: Task<Void, Never>?
  @ObservationIgnored private var driver: Task<Void, Never>?
  @ObservationIgnored private var isRequestingAccess = false

  init(
    context: PluginContext,
    source: any CalendarEventSource,
    environment: CalendarEnvironment
  ) {
    self.context = context
    self.source = source
    self.environment = environment
    let preferences = context.preference(forKey: Self.preferencesKey) ?? CalendarPreferences()
    let now = environment.now()
    self.preferences = preferences
    access = source.access
    agenda = Agenda(events: [], at: now, leadTime: preferences.leadTime)
    week = DaySchedule.week(from: now, in: environment.calendar)
    if access == .granted {
      startWatching()
    }
    refreshCommands()
  }

  // MARK: Access

  /// Responds to the user asking to use the calendar: prompts, or opens System Settings if macOS
  /// would no longer show a prompt.
  func connect() {
    checkAccess()
    switch access {
    case .undetermined: requestAccess()
    case .denied: Self.privacySettings.map(environment.open)
    case .granted: break
    }
  }

  /// Picks up a change made in System Settings, which macOS does not announce.
  func checkAccess() {
    setAccess(source.access)
  }

  private func requestAccess() {
    guard !isRequestingAccess else { return }
    isRequestingAccess = true
    context.run { [weak self, context, source] in
      // An error or a refusal shows up in `source.access`, which the user can act on.
      let isGranted = try? await context.requestAccess(to: .calendars) {
        try await source.requestAccess()
      }
      guard !Task.isCancelled, let self else { return }
      isRequestingAccess = false
      setAccess(isGranted == true ? .granted : source.access)
    }
  }

  private func setAccess(_ newAccess: CalendarAccess) {
    guard newAccess != access else { return }
    access = newAccess
    if newAccess == .granted {
      startWatching()
    } else {
      stopWatching()
    }
    refreshCommands()
  }

  // MARK: Loading

  /// Asks the calendar accounts for remote changes and reloads.
  func refresh() {
    checkAccess()
    if access == .granted {
      load(syncing: true)
    }
  }

  private func startWatching() {
    observer?.cancel()
    observer = context.run { [weak self, source] in
      await source.observeChanges { self?.load(after: CalendarModel.changeDelay) }
    }
    load()
  }

  private func stopWatching() {
    for task in [observer, loader, driver] {
      task?.cancel()
    }
    (observer, loader, driver) = (nil, nil, nil)
    events = nil
    calendars = []
    updateAgenda()
  }

  /// Replaces a load that is still in progress, whose result would be outdated.
  private func load(after delay: TimeInterval = 0, syncing: Bool = false) {
    guard access == .granted else { return }
    loader?.cancel()
    loader = context.run { [weak self, source, environment] in
      if delay > 0 {
        do {
          try await environment.sleep(delay)
        } catch {
          return
        }
      }
      let week = DaySchedule.week(from: environment.now(), in: environment.calendar)
      let snapshot = await source.snapshot(of: week, syncing: syncing)
      guard !Task.isCancelled else { return }
      self?.show(snapshot, of: week)
    }
  }

  private func show(_ snapshot: CalendarSnapshot, of week: DateInterval) {
    guard access == .granted else { return }
    self.week = week
    calendars = snapshot.calendars
    events = snapshot.events
    updateAgenda()
  }

  // MARK: Agenda

  /// Recomputes everything derived from the events and the current time.
  private func updateAgenda() {
    let visible = (events ?? []).filter {
      !$0.isDismissed && !preferences.hiddenCalendarIDs.contains($0.calendarID)
    }
    let now = environment.now()
    agenda = Agenda(events: visible, at: now, leadTime: preferences.leadTime)
    days =
      events == nil
      ? [] : DaySchedule.days(of: visible, in: week, calendar: environment.calendar)
    publishActivities()
    refreshCommands()
    waitForNextTransition()
  }

  private func publishActivities() {
    if let current = agenda.current {
      context.publish(current.currentActivity)
    } else {
      context.endActivity(key: ActivityKey.current)
    }
    if agenda.isUpcomingImminent, let upcoming = agenda.upcoming {
      context.publish(upcoming.upcomingActivity(leadTime: preferences.leadTime))
    } else {
      context.endActivity(key: ActivityKey.upcoming)
    }
  }

  private func waitForNextTransition() {
    driver?.cancel()
    driver = nil
    guard events != nil else { return }
    let tomorrow = DaySchedule.day(1, after: week.start, in: environment.calendar)
    let wakeUp = min(agenda.nextTransition ?? tomorrow, tomorrow)
    driver = context.run { [weak self, environment] in
      do {
        try await environment.sleep(max(0, wakeUp.timeIntervalSince(environment.now())))
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
      // Waking early, after the clock was set back, is harmless: it only starts a new wait.
      self?.transition(isNewDay: environment.now() >= tomorrow)
    }
  }

  private func transition(isNewDay: Bool) {
    guard access == .granted else { return }
    if isNewDay {
      // The week has moved on by a day. Showing the new events starts the next wait.
      load()
    } else {
      updateAgenda()
    }
  }

  // MARK: Preferences

  func isVisible(_ calendar: CalendarInfo) -> Bool {
    !preferences.hiddenCalendarIDs.contains(calendar.id)
  }

  func setVisible(_ isVisible: Bool, _ calendar: CalendarInfo) {
    if isVisible {
      preferences.hiddenCalendarIDs.remove(calendar.id)
    } else {
      preferences.hiddenCalendarIDs.insert(calendar.id)
    }
  }

  private func savePreferences() {
    do {
      try context.setPreference(preferences, forKey: Self.preferencesKey)
    } catch PluginContextError.inactive {
      // A settings view can outlive the plugin by one update; its last write is obsolete.
    } catch {
      assertionFailure("CalendarPreferences must always be encodable: \(error)")
    }
  }

  // MARK: Joining and commands

  func join(_ event: CalendarEvent) {
    if let link = event.link {
      environment.open(link.url)
    }
  }

  /// Offers only the actions that make sense in the current state.
  private func refreshCommands() {
    guard access == .granted else {
      context.setCommands([
        command(
          CommandKey.connect, L10n.string("Connect Calendar"), ["meeting", "permission"], "calendar"
        ) {
          $0.connect()
        }
      ])
      return
    }
    var commands = [
      command(
        CommandKey.refresh, L10n.string("Refresh Calendar"), ["sync", "reload", "meeting"],
        "arrow.clockwise"
      ) { $0.refresh() }
    ]
    if let next = agenda.nextJoinable {
      commands.append(
        joinCommand(CommandKey.joinNext, L10n.string("Join Next Meeting"), next, \.nextJoinable))
    }
    if let current = agenda.current {
      commands.append(
        joinCommand(CommandKey.joinCurrent, L10n.string("Join Current Meeting"), current, \.current)
      )
    }
    context.setCommands(commands)
  }

  private func joinCommand(
    _ key: String,
    _ title: String,
    _ event: CalendarEvent,
    _ meeting: any KeyPath<Agenda, CalendarEvent?> & Sendable
  ) -> PluginCommand {
    // "next" also finds a meeting that has just begun, which is what a latecomer looks for.
    command(key, title, ["next", "call", "video", event.title], "video") { model in
      model.agenda[keyPath: meeting].map(model.join)
    }
  }

  private func command(
    _ key: String,
    _ title: String,
    _ keywords: [String],
    _ systemImage: String,
    action: @escaping @MainActor @Sendable (CalendarModel) -> Void
  ) -> PluginCommand {
    PluginCommand(key: key, title: title, keywords: keywords, systemImage: systemImage) {
      [weak self] in
      self.map(action)
    }
  }
}
