import Foundation
import NotchPluginSDK
import Observation

/// The connected accessories, their batteries, and the Live Activities that announce them.
///
/// Nothing here runs unless Bluetooth access is already granted. While it is, the model holds one
/// source subscription, and, only while an accessory is connected, one sleeping poll task. Every
/// Live Activity it publishes expires by itself, so the notch is empty when nothing happens.
@Observable
@MainActor
final class BluetoothBatteryModel {
  /// What the UI knows about an accessory's battery.
  enum BatteryState: Hashable, Sendable {
    case level(Int)
    /// The first reads have not finished yet. Accessories attach their battery service late.
    case pending
    /// The accessory reports nothing through a public API. AirPods always land here.
    case unavailable
  }

  struct Device: Identifiable, Hashable {
    let peripheral: BluetoothPeripheral
    let battery: BatteryState
    let isLow: Bool

    var id: String { peripheral.address }
  }

  static let preferencesKey = "preferences"
  static let connectCommandKey = "bluetooth.connect"
  static let refreshCommandKey = "bluetooth.refresh"
  static let privacySettings = URL(
    string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth")

  static let connectActivityDuration: TimeInterval = 6
  static let lowBatteryActivityDuration: TimeInterval = 60
  /// An accessory that reconnects sooner than this after being announced is not announced again.
  static let announcementCooldown: TimeInterval = 30
  /// After waking, accessories reconnect in a burst. Nothing is announced during this window.
  static let wakeQuietWindow: TimeInterval = 15
  static let wakeReconcileDelay: TimeInterval = 5
  /// The compact notch fits about four activities, shared with every other plugin.
  static let maxVisibleAnnouncements = 2
  /// Reads that must finish before a missing level is shown as unavailable.
  static let pendingReads = 2

  private(set) var access: BluetoothAccess
  private(set) var isRequestingAccess = false
  private(set) var peripherals: [String: BluetoothPeripheral] = [:]
  private(set) var levels: [String: Int] = [:]
  private(set) var readCounts: [String: Int] = [:]
  var preferences: BluetoothBatteryPreferences {
    didSet {
      guard preferences != oldValue else { return }
      savePreferences()
      if !preferences.showsConnectActivity { endActivities(prefix: Self.connectPrefix) }
      if !preferences.showsLowBatteryAlerts { endActivities(prefix: Self.lowPrefix) }
      evaluateLowBattery()
    }
  }

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let source: any BluetoothSource
  @ObservationIgnored private let battery: any PeripheralBatteryReader
  @ObservationIgnored private let clock: BluetoothClock
  @ObservationIgnored private let open: @MainActor @Sendable (URL) -> Void
  @ObservationIgnored private var observation: (any BluetoothObservation)?
  @ObservationIgnored private var pollTask: Task<Void, Never>?
  @ObservationIgnored private var reconcileTask: Task<Void, Never>?
  @ObservationIgnored private var requestTask: Task<Void, Never>?
  @ObservationIgnored private var tracker = LowBatteryTracker()
  @ObservationIgnored private var lastAnnounced: [String: Date] = [:]
  @ObservationIgnored private var quietUntil = Date.distantPast
  @ObservationIgnored private var showing: [String: ShownActivity] = [:]
  @ObservationIgnored private var generationCounter = 0
  @ObservationIgnored private var isStopped = false

  /// A published activity and the task that ends it.
  private struct ShownActivity {
    let generation: Int
    let expiry: Task<Void, Never>
  }

  private static let connectPrefix = "connect."
  private static let lowPrefix = "low."

  init(
    context: PluginContext,
    source: any BluetoothSource,
    battery: any PeripheralBatteryReader,
    clock: BluetoothClock,
    open: @escaping @MainActor @Sendable (URL) -> Void
  ) {
    self.context = context
    self.source = source
    self.battery = battery
    self.clock = clock
    self.open = open
    preferences = context.preference(forKey: Self.preferencesKey) ?? BluetoothBatteryPreferences()
    // Reading the authorization never prompts.
    access = source.access
    if access == .granted {
      beginObserving()
    }
    refreshCommands()
  }

  /// The connected accessories in a stable order, with their battery state.
  var devices: [Device] {
    peripherals.values
      .sorted { ($0.name, $0.address) < ($1.name, $1.address) }
      .map { peripheral in
        let level = levels[peripheral.address]
        let state: BatteryState =
          if let level {
            .level(level)
          } else if readCounts[peripheral.address, default: 0] < Self.pendingReads {
            .pending
          } else {
            .unavailable
          }
        return Device(
          peripheral: peripheral,
          battery: state,
          isLow: level.map { $0 <= preferences.lowBatteryThreshold } ?? false
        )
      }
  }

  // MARK: Access

  /// Responds to the user asking to use Bluetooth: prompts, or opens System Settings if macOS
  /// would no longer show a prompt.
  func connect() {
    guard !isStopped else { return }
    checkAccess()
    switch access {
    case .undetermined: requestAccess()
    case .denied: Self.privacySettings.map(open)
    case .granted, .restricted, .unavailable: break
    }
  }

  /// Picks up a change made in System Settings, which macOS does not announce.
  func checkAccess() {
    guard !isStopped else { return }
    setAccess(source.access)
  }

  private func requestAccess() {
    guard !isRequestingAccess else { return }
    isRequestingAccess = true
    requestTask = context.run { [weak self, context, source] in
      // A refusal or an error shows up in `source.access`, which the user can act on.
      _ = try? await context.requestAccess(to: .bluetooth) { try await source.requestAccess() }
      guard !Task.isCancelled, let self, !isStopped else { return }
      isRequestingAccess = false
      requestTask = nil
      setAccess(source.access)
    }
  }

  private func setAccess(_ newAccess: BluetoothAccess) {
    let didChange = newAccess != access
    access = newAccess
    if newAccess == .granted {
      beginObserving()
    } else {
      tearDownObservation()
    }
    if didChange {
      refreshCommands()
    }
  }

  // MARK: Observing

  /// Subscribes first and snapshots second, so a device that connects in between is not lost. A
  /// device found by the snapshot is adopted silently: it was connected before we looked.
  private func beginObserving() {
    guard observation == nil, !isStopped else { return }
    observation = source.observe { [weak self] event in
      self?.handle(event)
    }
    reconcile()
  }

  private func tearDownObservation() {
    observation?.cancel()
    observation = nil
    cancelPolling()
    reconcileTask?.cancel()
    reconcileTask = nil
    for key in Array(showing.keys) {
      endActivity(key)
    }
    peripherals.removeAll()
    levels.removeAll()
    readCounts.removeAll()
    lastAnnounced.removeAll()
  }

  private func handle(_ event: BluetoothEvent) {
    guard !isStopped, observation != nil else { return }
    switch event {
    case .connected(let peripheral):
      guard peripherals[peripheral.address] == nil else { return }
      add(peripheral)
      startPolling()
      announceConnection(of: peripheral)
    case .disconnected(let address):
      guard peripherals[address] != nil else { return }
      remove(address)
      if peripherals.isEmpty {
        cancelPolling()
      }
    case .wake:
      quietUntil = clock.now().addingTimeInterval(Self.wakeQuietWindow)
      scheduleReconcile()
    }
  }

  /// Makes the known devices match what the system reports. Silent: it never announces.
  private func reconcile() {
    guard observation != nil, !isStopped else { return }
    let current = Dictionary(
      source.connectedPeripherals().map { ($0.address, $0) },
      uniquingKeysWith: { first, _ in first }
    )
    for address in peripherals.keys where current[address] == nil {
      remove(address)
    }
    for (address, peripheral) in current where peripherals[address] == nil {
      add(peripheral)
    }
    if peripherals.isEmpty {
      cancelPolling()
    } else if pollTask == nil {
      startPolling()
    }
  }

  /// After a wake the accessories reconnect on their own schedule, so look again a bit later.
  private func scheduleReconcile() {
    reconcileTask?.cancel()
    reconcileTask = context.run { [weak self, clock] in
      do {
        try await clock.sleep(Self.wakeReconcileDelay)
      } catch {
        return
      }
      guard !Task.isCancelled, let self else { return }
      reconcileTask = nil
      reconcile()
    }
  }

  private func add(_ peripheral: BluetoothPeripheral) {
    peripherals[peripheral.address] = peripheral
    readCounts[peripheral.address] = 0
    levels[peripheral.address] = nil
  }

  private func remove(_ address: String) {
    peripherals[address] = nil
    levels[address] = nil
    readCounts[address] = nil
    endActivity(Self.connectKey(address))
    endActivity(Self.lowKey(address))
  }

  // MARK: Battery

  /// Reads now, then at the pace of `BatteryPollSchedule`. Restarting resets the pace, so a newly
  /// connected accessory gets the quick first reads.
  private func startPolling() {
    pollTask?.cancel()
    pollTask = context.run { [weak self, clock] in
      var reads = 0
      while !Task.isCancelled {
        guard let self, pollOnce() else { return }
        reads += 1
        do {
          try await clock.sleep(BatteryPollSchedule.delay(afterRead: reads))
        } catch {
          return
        }
      }
    }
  }

  private func cancelPolling() {
    pollTask?.cancel()
    pollTask = nil
  }

  /// One tick. Returns `false` when polling should end.
  private func pollOnce() -> Bool {
    guard !isStopped else { return false }
    checkAccess()
    guard access == .granted, observation != nil else { return false }
    reconcile()
    guard !peripherals.isEmpty else { return false }
    applyReadings(battery.levels())
    return true
  }

  /// Reads the batteries now, for the Refresh button and command.
  func refresh() {
    checkAccess()
    guard access == .granted, observation != nil else { return }
    reconcile()
    guard !peripherals.isEmpty else { return }
    applyReadings(battery.levels())
  }

  private func applyReadings(_ readings: [String: Int]) {
    for address in peripherals.keys {
      readCounts[address, default: 0] += 1
      let level = readings[address].flatMap { (1...100).contains($0) ? $0 : nil }
      let previous = levels[address]
      levels[address] = level
      if level != previous, let peripheral = peripherals[address] {
        republishConnection(of: peripheral)
      }
    }
    evaluateLowBattery()
  }

  private func evaluateLowBattery() {
    for peripheral in peripherals.values.sorted(by: {
      ($0.name, $0.address) < ($1.name, $1.address)
    }) {
      guard let percent = levels[peripheral.address] else { continue }
      let didCross = tracker.update(
        address: peripheral.address,
        percent: percent,
        threshold: preferences.lowBatteryThreshold
      )
      guard didCross, preferences.showsLowBatteryAlerts else { continue }
      if !announceLowBattery(of: peripheral, percent: percent) {
        // No room in the notch right now: look again at the next reading instead of losing it.
        tracker.unflag(peripheral.address)
      }
    }
  }

  // MARK: Live Activities

  private static func connectKey(_ address: String) -> String { connectPrefix + address }
  private static func lowKey(_ address: String) -> String { lowPrefix + address }

  private func announceConnection(of peripheral: BluetoothPeripheral) {
    guard preferences.showsConnectActivity else { return }
    let now = clock.now()
    guard now >= quietUntil else { return }
    lastAnnounced = lastAnnounced.filter { _, date in
      date <= now && now.timeIntervalSince(date) < Self.announcementCooldown
    }
    guard lastAnnounced[peripheral.address] == nil else { return }
    guard visibleCount(prefix: Self.connectPrefix) < Self.maxVisibleAnnouncements else { return }
    lastAnnounced[peripheral.address] = now
    show(
      connectionActivity(for: peripheral),
      key: Self.connectKey(peripheral.address),
      duration: Self.connectActivityDuration
    )
  }

  /// A level that arrives while the connection is still on screen updates it in place, without
  /// moving it or extending its time.
  private func republishConnection(of peripheral: BluetoothPeripheral) {
    guard showing[Self.connectKey(peripheral.address)] != nil else { return }
    context.publish(connectionActivity(for: peripheral))
  }

  private func connectionActivity(for peripheral: BluetoothPeripheral) -> LiveActivity {
    let content: LiveActivity.Content =
      if let level = levels[peripheral.address] {
        .text("\(level)%")
      } else {
        .text(L10n.string("Connected"))
      }
    return LiveActivity(
      key: Self.connectKey(peripheral.address),
      title: L10n.format("%@ connected", peripheral.name),
      systemImage: peripheral.kind.systemImage,
      content: content,
      priority: .standard
    )
  }

  /// Returns `false` when the cap kept it off the screen.
  private func announceLowBattery(of peripheral: BluetoothPeripheral, percent: Int) -> Bool {
    guard visibleCount(prefix: Self.lowPrefix) < Self.maxVisibleAnnouncements else { return false }
    show(
      LiveActivity(
        key: Self.lowKey(peripheral.address),
        title: L10n.format("%@ battery low", peripheral.name),
        systemImage: Self.lowBatterySymbol(percent),
        content: .text("\(percent)%"),
        priority: .timeSensitive
      ),
      key: Self.lowKey(peripheral.address),
      duration: Self.lowBatteryActivityDuration
    )
    return true
  }

  private static func lowBatterySymbol(_ percent: Int) -> String {
    percent <= 10 ? "battery.0percent" : "battery.25percent"
  }

  private func visibleCount(prefix: String) -> Int {
    showing.keys.filter { $0.hasPrefix(prefix) }.count
  }

  /// Publishes `activity` and ends it after `duration`. Showing a key again restarts its timer, and
  /// the generation keeps a timer that was just cancelled from ending the new activity.
  private func show(_ activity: LiveActivity, key: String, duration: TimeInterval) {
    showing[key]?.expiry.cancel()
    generationCounter += 1
    let generation = generationCounter
    context.publish(activity)
    let expiry = context.run { [weak self, clock] in
      do {
        try await clock.sleep(duration)
      } catch {
        return
      }
      guard let self, showing[key]?.generation == generation else { return }
      endActivity(key)
    }
    showing[key] = ShownActivity(generation: generation, expiry: expiry)
  }

  private func endActivity(_ key: String) {
    guard let shown = showing.removeValue(forKey: key) else { return }
    shown.expiry.cancel()
    context.endActivity(key: key)
  }

  private func endActivities(prefix: String) {
    for key in showing.keys where key.hasPrefix(prefix) {
      endActivity(key)
    }
  }

  // MARK: Commands and lifecycle

  private func refreshCommands() {
    var commands: [PluginCommand] = []
    if access.isActionable {
      commands.append(
        PluginCommand(
          key: Self.connectCommandKey,
          title: access == .denied
            ? L10n.string("Open Bluetooth Privacy Settings") : L10n.string("Connect Bluetooth"),
          keywords: ["accessories", "airpods", "permission", "headphones"],
          systemImage: "headphones"
        ) { [weak self] in
          self?.connect()
        })
    }
    if access == .granted {
      commands.append(
        PluginCommand(
          key: Self.refreshCommandKey,
          title: L10n.string("Refresh Bluetooth Battery"),
          keywords: ["accessories", "airpods", "mouse", "keyboard", "headphones"],
          systemImage: "arrow.clockwise"
        ) { [weak self] in
          self?.refresh()
        })
    }
    context.setCommands(commands)
  }

  /// Releases every observer, task and activity. Nothing is delivered afterwards.
  func stop() {
    guard !isStopped else { return }
    isStopped = true
    requestTask?.cancel()
    requestTask = nil
    isRequestingAccess = false
    tearDownObservation()
  }

  private func savePreferences() {
    do {
      try context.setPreference(preferences, forKey: Self.preferencesKey)
    } catch PluginContextError.inactive {
      // A settings view can outlive the plugin by one update; its last write is obsolete.
    } catch {
      assertionFailure("BluetoothBatteryPreferences must always be encodable: \(error)")
    }
  }
}
