import Foundation
import NotchPluginSDK
import Observation

/// Decides whether the user is in a call from the microphone and camera signals, keeps the Live
/// Activity and the week of minutes, and releases everything in `shutDown()`.
///
/// Nothing polls. The source calls back when the hardware changes; the only timer is one sleeping
/// task that exists while a start or end debounce is pending. Nothing here reads audio or video.
@Observable
@MainActor
final class MeetingStatusModel {
  static let activityKey = "in-call"
  static let persistPreferenceKey = "persistDailyTotals"
  static let totalsPreferenceKey = "dailyTotals"

  /// The last reading of the hardware.
  private(set) var snapshot: MeetingSignalSnapshot = .idle
  /// When the current call began; `nil` outside a call.
  private(set) var callStartedAt: Date?
  /// The app that held the microphone during the current call, when it could be named.
  private(set) var callAppName: String?
  /// Whether the camera was in use at any time of the current call, so the icon does not flip
  /// back to the microphone when the camera drops during the grace period.
  private var callUsedCamera = false
  private(set) var persistsDailyTotals: Bool

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let source: any MeetingSignalSource
  @ObservationIgnored private let clock: MeetingStatusClock
  @ObservationIgnored private var machine: MeetingStateMachine
  private var ledger: MeetingMinutesLedger
  @ObservationIgnored private var observation: (any MeetingSignalObservation)?
  @ObservationIgnored private var deadlineTask: Task<Void, Never>?
  @ObservationIgnored private var armedDeadline: Date?
  @ObservationIgnored private var armGeneration = 0
  @ObservationIgnored private var publishedActivity: LiveActivity?
  /// True between `systemWillSleep` and `systemDidWake`. Readings in between are ignored: a late
  /// hardware event just before sleep must not bring the call back, with the sleep counted in it.
  @ObservationIgnored private var isAsleep = false
  /// Set once by `shutDown()`. Late callbacks check it, so a stopped model changes nothing.
  @ObservationIgnored private var isShutDown = false

  init(
    context: PluginContext,
    source: any MeetingSignalSource,
    clock: MeetingStatusClock,
    timing: MeetingStateMachine.Timing = .init()
  ) {
    self.context = context
    self.source = source
    self.clock = clock
    machine = MeetingStateMachine(timing: timing)

    let persists = context.preference(Bool.self, forKey: Self.persistPreferenceKey) ?? false
    persistsDailyTotals = persists
    if persists,
      let stored = context.preference([String: Int].self, forKey: Self.totalsPreferenceKey)
    {
      ledger = .restored(from: stored, now: clock.now(), calendar: clock.calendar())
    } else {
      ledger = MeetingMinutesLedger()
    }

    observation = source.observe { [weak self] in self?.handle($0) }
    // A change between the first read and the subscription would otherwise go unnoticed.
    refresh()
  }

  // MARK: Reading

  var isInCall: Bool { callStartedAt != nil }

  /// The seven days ending today, oldest first. Closed calls only: the one in progress is added
  /// when it ends. Reads the clock, so a view that renders after midnight shows the new window.
  func weekDays() -> [MeetingDayTotal] {
    ledger.days(endingAt: clock.now(), calendar: clock.calendar())
  }

  func weekTotalMinutes() -> Int {
    ledger.totalMinutes(endingAt: clock.now(), calendar: clock.calendar())
  }

  // MARK: Settings

  /// Opt in or out of keeping daily totals across restarts. Off is the default, and turning it off
  /// deletes what was stored.
  func setPersistsDailyTotals(_ isOn: Bool) {
    guard !isShutDown, isOn != persistsDailyTotals else { return }
    do {
      try context.setPreference(isOn, forKey: Self.persistPreferenceKey)
    } catch {
      return
    }
    persistsDailyTotals = isOn
    if isOn {
      saveTotals()
    } else {
      try? context.setPreference(
        Optional<[String: Int]>.none, forKey: Self.totalsPreferenceKey)
    }
  }

  // MARK: Reacting

  func handle(_ event: MeetingSignalEvent) {
    switch event {
    case .hardwareChanged:
      refresh()
    case .systemWillSleep:
      endForSleep()
    case .systemDidWake:
      isAsleep = false
      refresh()
    }
  }

  /// A call does not continue while the Mac sleeps, so it ends now and the minutes asleep are not
  /// counted. If the hardware is still in use on wake, the next reading starts a new call.
  private func endForSleep() {
    guard !isShutDown, context.isActive else { return }
    isAsleep = true
    apply(machine.finish(at: clock.now()))
    present()
    armDeadline()
  }

  /// Re-reads the hardware and moves the state machine. Called by the source and by the debounce
  /// timer, so a missed event is repaired by the next one.
  func refresh() {
    guard !isShutDown, context.isActive, !isAsleep else { return }
    snapshot = source.snapshot
    let transitions = machine.update(isActive: snapshot.isActive, at: clock.now())
    apply(transitions)
    if machine.phase != .idle {
      // Names and sources are taken from the start of the debounce, not only once it is confirmed.
      if let name = snapshot.appName { callAppName = name }
      if snapshot.isCameraInUse { callUsedCamera = true }
    } else {
      // A blip that never became a call leaves nothing behind.
      callAppName = nil
      callUsedCamera = false
    }
    present()
    armDeadline()
  }

  func shutDown() {
    guard !isShutDown else { return }
    observation?.cancel()
    observation = nil
    deadlineTask?.cancel()
    deadlineTask = nil
    armedDeadline = nil
    // A call in progress counts up to now, so stopping the plugin does not lose it.
    apply(machine.finish(at: clock.now()))
    isShutDown = true
    callStartedAt = nil
    callAppName = nil
    callUsedCamera = false
    publishedActivity = nil
    context.endActivity(key: Self.activityKey)
  }

  private func apply(_ transitions: [MeetingStateMachine.Transition]) {
    for transition in transitions {
      switch transition {
      case .callStarted:
        break
      case .callEnded(let start, let end):
        callAppName = nil
        callUsedCamera = false
        ledger.record(from: start, to: end, calendar: clock.calendar())
        ledger.prune(now: clock.now(), calendar: clock.calendar())
        saveTotals()
      }
    }
  }

  private func saveTotals() {
    guard persistsDailyTotals else { return }
    ledger.prune(now: clock.now(), calendar: clock.calendar())
    try? context.setPreference(ledger.secondsByDay, forKey: Self.totalsPreferenceKey)
  }

  // MARK: Publishing

  private func present() {
    callStartedAt = machine.callStart
    guard let start = machine.callStart else {
      if publishedActivity != nil {
        publishedActivity = nil
        context.endActivity(key: Self.activityKey)
      }
      return
    }
    let activity = LiveActivity(
      key: Self.activityKey,
      title: MeetingStatusFormatting.activityTitle(appName: callAppName),
      systemImage: callUsedCamera ? "video.fill" : "mic.fill",
      content: .elapsed(since: start),
      priority: .standard,
      relevantContexts: [.meeting]
    )
    guard activity != publishedActivity else { return }
    publishedActivity = activity
    context.publish(activity)
  }

  /// Arms one sleeping task for the pending debounce, if there is one. Idle and in-call states
  /// have no deadline, so nothing sleeps at rest.
  private func armDeadline() {
    guard let deadline = machine.deadline else {
      deadlineTask?.cancel()
      deadlineTask = nil
      armedDeadline = nil
      return
    }
    guard armedDeadline != deadline else { return }
    deadlineTask?.cancel()
    armedDeadline = deadline
    armGeneration &+= 1
    let generation = armGeneration
    let delay = max(0, deadline.timeIntervalSince(clock.now()))
    deadlineTask = context.run { [weak self, clock] in
      do {
        try await clock.sleep(delay)
      } catch {
        return
      }
      guard let self, !self.isShutDown, self.armGeneration == generation else { return }
      self.armedDeadline = nil
      self.refresh()
    }
  }
}
