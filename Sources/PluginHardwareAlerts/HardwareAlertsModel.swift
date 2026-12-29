import Foundation
import NotchPluginSDK
import Observation

/// Turns hardware events into at most one Live Activity.
///
/// Nothing here polls. Two short-lived tasks exist: the charger confirmation (three re-reads, only
/// while a candidate exists) and the USB settle wait (only while an arrival is pending).
@Observable
@MainActor
final class HardwareAlertsModel {
  static let preferencesKey = "preferences"
  static let activityKey = "alert"
  static let dismissCommandKey = "dismiss-alert"

  /// A USB 3 device can enumerate at high speed and re-enumerate at super speed; judging at
  /// arrival would call that a slow link.
  static let usbSettleDelay: TimeInterval = 2
  /// After a wake every USB device re-enumerates. Judging arrivals during that churn reports the
  /// first, lower speed as "slower than before" and burns the cooldown on a false alert.
  static let wakeQuietWindow: TimeInterval = 15
  static let confirmationReads = 3
  static let confirmationInterval: TimeInterval = 15

  private struct PendingArrival {
    var link: USBLink
    var deadline: Date
  }

  /// The alerts currently shown, in the order they were raised.
  private(set) var alerts: [HardwareAlert] = []

  var preferences: HardwareAlertsPreferences {
    didSet {
      guard preferences != oldValue, !isStopped else { return }
      savePreferences()
      preferencesDidChange(from: oldValue)
    }
  }

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let source: any HardwareEventSource
  @ObservationIgnored private let clock: AlertClock
  @ObservationIgnored private var center: AlertCenter
  @ObservationIgnored private var isStopped = false
  /// Bumped whenever observation restarts or stops. Handlers and tasks compare it after every
  /// suspension, so nothing from an earlier observation can act.
  @ObservationIgnored private var generation: UInt64 = 0
  @ObservationIgnored private var watch: HardwareWatch = []

  @ObservationIgnored private var pendingArrivals: [UInt64: PendingArrival] = [:]
  /// USB arrivals are ignored until this moment, which is set after a wake.
  @ObservationIgnored private var quietUntil = Date.distantPast
  @ObservationIgnored private var settleTask: Task<Void, Never>?
  @ObservationIgnored private var confirmationTask: Task<Void, Never>?
  /// Counter of adapter connections: increases each time an adapter is seen after none was.
  @ObservationIgnored private var adapterConnection: UInt64?
  @ObservationIgnored private var nextAdapterConnection: UInt64 = 1

  @ObservationIgnored private var publishedActivity: LiveActivity?
  @ObservationIgnored private var hasDismissCommand = false

  init(context: PluginContext, source: any HardwareEventSource, clock: AlertClock) {
    self.context = context
    self.source = source
    self.clock = clock
    let preferences =
      context.preference(HardwareAlertsPreferences.self, forKey: Self.preferencesKey)
      ?? HardwareAlertsPreferences()
    self.preferences = preferences
    center = AlertCenter(cooldown: preferences.cooldown)
  }

  // MARK: Lifecycle

  /// Registers observers for the checks that are switched on. Called once from `start()`.
  func begin() {
    guard !isStopped else { return }
    watch = preferences.watch
    startObservation()
  }

  /// Synchronous and idempotent. Nothing is delivered or published afterwards.
  func stop() {
    guard !isStopped else { return }
    isStopped = true
    generation &+= 1
    cancelTasks()
    pendingArrivals.removeAll()
    source.stop()
    alerts = []
    publishedActivity = nil
    hasDismissCommand = false
    context.endActivity(key: Self.activityKey)
    context.setCommands([])
  }

  // MARK: Preferences

  private func preferencesDidChange(from old: HardwareAlertsPreferences) {
    center.cooldown = preferences.cooldown
    let newWatch = preferences.watch
    guard newWatch != watch else { return }
    let removed = watch.subtracting(newWatch)
    watch = newWatch
    if removed.contains(.usb) {
      center.clear(kind: .usb)
    }
    if removed.contains(.charger) {
      center.clear(kind: .charger)
      adapterConnection = nil
    }
    startObservation()
    refreshAlerts()
  }

  private func savePreferences() {
    do {
      try context.setPreference(preferences, forKey: Self.preferencesKey)
    } catch PluginContextError.inactive {
      // A settings view can outlive the plugin by one update; its last write is obsolete.
    } catch {
      assertionFailure("HardwareAlertsPreferences must always be encodable: \(error)")
    }
  }

  // MARK: Observation

  /// (Re)starts the event source for `watch`, dropping every transient wait first.
  private func startObservation() {
    generation &+= 1
    let generation = generation
    cancelTasks()
    pendingArrivals.removeAll()
    guard !watch.isEmpty else {
      source.stop()
      return
    }
    source.start(watching: watch) { [weak self] event in
      self?.handle(event, generation: generation)
    }
    if watch.contains(.charger), isCurrent(generation) {
      evaluateCharger()
    }
  }

  private func isCurrent(_ generation: UInt64) -> Bool {
    !isStopped && generation == self.generation && context.isActive
  }

  private func cancelTasks() {
    settleTask?.cancel()
    settleTask = nil
    confirmationTask?.cancel()
    confirmationTask = nil
  }

  private func handle(_ event: HardwareEvent, generation: UInt64) {
    guard isCurrent(generation) else { return }
    switch event {
    case .powerSourceChanged:
      guard watch.contains(.charger) else { return }
      evaluateCharger()
    case .usbPresent(let link):
      guard watch.contains(.usb), !link.isHub else { return }
      learn(link)
    case .usbArrived(let link):
      guard watch.contains(.usb), !link.isHub else { return }
      let now = clock.now()
      guard now >= quietUntil else { return }
      pendingArrivals[link.entryID] = PendingArrival(
        link: link, deadline: now.addingTimeInterval(Self.usbSettleDelay))
      armSettleTask()
    case .woke:
      guard watch.contains(.usb) else { return }
      pendingArrivals.removeAll()
      settleTask?.cancel()
      settleTask = nil
      quietUntil = clock.now().addingTimeInterval(Self.wakeQuietWindow)
    case .usbRemoved(let entryID):
      guard watch.contains(.usb) else { return }
      pendingArrivals[entryID] = nil
      if pendingArrivals.isEmpty {
        settleTask?.cancel()
        settleTask = nil
      }
      center.connectionEnded(kind: .usb, connection: entryID)
      refreshAlerts()
    }
  }

  // MARK: USB

  private func learn(_ link: USBLink) {
    var baselines = preferences.baselines
    if baselines.learn(key: link.modelKey, name: link.name, speed: link.speed) {
      preferences.baselines = baselines
    }
  }

  /// One task sleeps until the earliest pending arrival has settled, then judges everything due.
  private func armSettleTask() {
    guard settleTask == nil, !pendingArrivals.isEmpty else { return }
    let generation = generation
    settleTask = context.run { [weak self] in
      await self?.settleLoop(generation: generation)
    }
  }

  private func settleLoop(generation: UInt64) async {
    while isCurrent(generation), !Task.isCancelled,
      let next = pendingArrivals.values.map(\.deadline).min()
    {
      let wait = next.timeIntervalSince(clock.now())
      if wait > 0 {
        do {
          try await clock.sleep(wait)
        } catch {
          return
        }
        guard isCurrent(generation), !Task.isCancelled else { return }
      }
      let now = clock.now()
      let due = pendingArrivals.filter { $0.value.deadline <= now }
        .sorted { ($0.value.deadline, $0.key) < ($1.value.deadline, $1.key) }
      for (entryID, arrival) in due {
        pendingArrivals[entryID] = nil
        judge(arrival.link)
      }
    }
    if isCurrent(generation), !Task.isCancelled {
      settleTask = nil
    }
  }

  /// Compares a settled link with the best this model has reached before, then learns it.
  private func judge(_ link: USBLink) {
    let best = preferences.baselines.bestSpeed(for: link.modelKey)
    if let best, link.speed < best {
      raise(
        HardwareAlert(
          key: .usb(model: link.modelKey),
          connection: link.entryID,
          raisedAt: clock.now(),
          title: link.name,
          pillText: L10n.format("USB %@", link.speed.label),
          message: L10n.format(
            "%1$@ is linked at %2$@, slower than the %3$@ it reached before. Try another cable or port.",
            link.name, link.speed.label, best.label),
          systemImage: "cable.connector",
          usbSpeed: link.speed
        ))
    }
    learn(link)
  }

  // MARK: Charger

  private func evaluateCharger() {
    // A failed read says nothing about the charger: keep the current state.
    guard let reading = source.readCharger() else { return }
    switch ChargerAssessment(reading) {
    case .noAdapter:
      if let connection = adapterConnection {
        adapterConnection = nil
        confirmationTask?.cancel()
        confirmationTask = nil
        center.connectionEnded(kind: .charger, connection: connection)
        refreshAlerts()
      }
    case .ok:
      _ = ensureAdapterConnection()
      confirmationTask?.cancel()
      confirmationTask = nil
      // The load no longer exceeds the charger: the warning is stale.
      if center.resolve(.charger) {
        refreshAlerts()
      }
    case .candidate:
      let connection = ensureAdapterConnection()
      armConfirmation(connection: connection)
    }
  }

  private func ensureAdapterConnection() -> UInt64 {
    if let adapterConnection { return adapterConnection }
    let connection = nextAdapterConnection
    nextAdapterConnection += 1
    adapterConnection = connection
    return connection
  }

  /// Re-reads the charger `confirmationReads` times, `confirmationInterval` apart. Every read
  /// must still be a candidate; the first that is not ends the wait without an alert.
  private func armConfirmation(connection: UInt64) {
    guard confirmationTask == nil,
      center.outcome(for: .charger, connection: connection, now: clock.now()) == .shown
    else {
      return
    }
    let generation = generation
    confirmationTask = context.run { [weak self] in
      await self?.confirmLoop(connection: connection, generation: generation)
    }
  }

  private func confirmLoop(connection: UInt64, generation: UInt64) async {
    var latest: ChargerAssessment.Detail?
    for _ in 0..<Self.confirmationReads {
      do {
        try await clock.sleep(Self.confirmationInterval)
      } catch {
        return
      }
      guard isCurrent(generation), !Task.isCancelled, adapterConnection == connection else {
        return
      }
      guard let reading = source.readCharger(),
        case .candidate(let detail) = ChargerAssessment(reading)
      else {
        confirmationTask = nil
        return
      }
      latest = detail
    }
    confirmationTask = nil
    guard let latest else { return }
    let rated = latest.ratedWatts
    let drain = Int(latest.drainWatts.rounded())
    raise(
      HardwareAlert(
        key: .charger,
        connection: connection,
        raisedAt: clock.now(),
        title: L10n.string("Charger"),
        pillText: L10n.format("%lld W charger", rated),
        message: L10n.format(
          "The load exceeds what your %1$lld W charger delivers: the battery is supplying about %2$lld W while plugged in.",
          rated, drain),
        systemImage: "bolt.trianglebadge.exclamationmark"
      ))
  }

  // MARK: Alerts

  private func raise(_ alert: HardwareAlert) {
    guard center.raise(alert) == .shown else { return }
    refreshAlerts()
  }

  func dismiss(_ alert: HardwareAlert) {
    guard !isStopped, let removed = center.dismiss(alert.key) else { return }
    acceptSpeed(of: [removed])
    refreshAlerts()
  }

  func dismissAll() {
    guard !isStopped else { return }
    let removed = center.dismissAll()
    guard !removed.isEmpty else { return }
    acceptSpeed(of: removed)
    refreshAlerts()
  }

  /// Dismissing a slow-link alert accepts that speed as normal for the device model.
  private func acceptSpeed(of dismissed: [HardwareAlert]) {
    var baselines = preferences.baselines
    var changed = false
    for alert in dismissed where alert.key.kind == .usb {
      if let speed = alert.usbSpeed, baselines.lower(key: alert.key.subject, to: speed) {
        changed = true
      }
    }
    if changed {
      preferences.baselines = baselines
    }
  }

  private func refreshAlerts() {
    alerts = center.active
    publishActivity()
  }

  private func publishActivity() {
    guard !isStopped, context.isActive else { return }
    guard let lead = alerts.last else {
      if publishedActivity != nil {
        publishedActivity = nil
        context.endActivity(key: Self.activityKey)
      }
      if hasDismissCommand {
        hasDismissCommand = false
        context.setCommands([])
      }
      return
    }

    let extra = alerts.count - 1
    let activity = LiveActivity(
      key: Self.activityKey,
      title: lead.title,
      systemImage: lead.systemImage,
      content: .text(extra > 0 ? "\(lead.pillText) +\(extra)" : lead.pillText),
      priority: .standard,
      action: LiveActivity.Action(
        title: L10n.string("Dismiss"), commandKey: Self.dismissCommandKey)
    )
    if !hasDismissCommand {
      hasDismissCommand = true
      context.setCommands([
        PluginCommand(
          key: Self.dismissCommandKey,
          title: L10n.string("Dismiss Hardware Alerts"),
          keywords: ["usb", "charger", "alert", "warning"],
          systemImage: "xmark.circle"
        ) { [weak self] in
          self?.dismissAll()
        }
      ])
    }
    if activity != publishedActivity {
      publishedActivity = activity
      context.publish(activity)
    }
  }
}
