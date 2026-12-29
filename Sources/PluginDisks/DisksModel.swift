import Foundation
import NotchPluginSDK
import Observation

/// The mounted external volumes, their eject state and the Live Activities that announce them.
///
/// While the plugin runs it holds one passive observation of mount events and nothing else: no
/// timer, no polling task. Capacities are read at start, on a mount event, and when the tab is
/// shown (at most every `refreshInterval`). Every Live Activity it publishes ends by itself.
@Observable
@MainActor
final class DisksModel {
  static let preferencesKey = "preferences"

  static let connectActivityDuration: TimeInterval = 6
  static let ejectedActivityDuration: TimeInterval = 8
  /// How long "Safe to remove" stays in the tab after the volume has left the list.
  static let noticeDuration: TimeInterval = 10
  /// Free space is read again when the tab is shown, but not more often than this.
  static let refreshInterval: TimeInterval = 10
  /// The compact notch fits about four activities, shared with every other plugin.
  static let maxVisibleAnnouncements = 2

  private(set) var mounted: [String: DiskVolume] = [:]
  private(set) var ejectStates: [String: DiskEjectState] = [:]
  private(set) var notice: DiskEjectNotice?
  var preferences: DiskPreferences {
    didSet {
      guard preferences != oldValue else { return }
      savePreferences()
      if !preferences.showsConnectActivity { endActivities(prefix: DiskActivities.connectedPrefix) }
      // Capacities of network shares are not read until they are listed.
      if preferences.includesNetworkVolumes && !oldValue.includesNetworkVolumes {
        reconcile(announcesNew: false)
      }
    }
  }

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let source: any DiskSource
  @ObservationIgnored private let ejector: any DiskEjecting
  @ObservationIgnored private let clock: DiskClock
  @ObservationIgnored private var observation: (any DiskObservation)?
  @ObservationIgnored private var ejectTasks: [String: Task<Void, Never>] = [:]
  @ObservationIgnored private var noticeTask: Task<Void, Never>?
  @ObservationIgnored private var showing: [String: ShownActivity] = [:]
  @ObservationIgnored private var lastRefresh = Date.distantPast
  @ObservationIgnored private var generationCounter = 0
  @ObservationIgnored private var isStopped = false

  /// A published activity and the task that ends it.
  private struct ShownActivity {
    let generation: Int
    let expiry: Task<Void, Never>
  }

  init(
    context: PluginContext,
    source: any DiskSource,
    ejector: any DiskEjecting,
    clock: DiskClock
  ) {
    self.context = context
    self.source = source
    self.ejector = ejector
    self.clock = clock
    preferences = context.preference(forKey: Self.preferencesKey) ?? DiskPreferences()
    // Subscribe first and snapshot second, so a volume that mounts in between is not lost. What
    // the snapshot finds was mounted before we looked and is adopted without an announcement.
    observation = source.observe { [weak self] event in
      self?.handle(event)
    }
    reconcile(announcesNew: false)
  }

  /// The volumes to show: external media, plus network shares and disk images if enabled.
  var volumes: [DiskVolume] {
    DiskFilter.listed(Array(mounted.values), preferences: preferences)
  }

  // MARK: Events

  private func handle(_ event: DiskEvent) {
    guard !isStopped, observation != nil else { return }
    switch event {
    case .mounted(let volume):
      let isNew = mounted[volume.mountPath] == nil
      mounted[volume.mountPath] = volume
      guard isNew else { return }
      announceConnection(of: volume)
    case .willUnmount(let path):
      endActivity(DiskActivities.connectedKey(path))
    case .unmounted(let path):
      removeVolume(at: path)
    case .rescan:
      reconcile(announcesNew: true)
    }
  }

  /// Makes the known volumes match what the system reports. A volume that appeared since the last
  /// look and whose mount event has not arrived yet is announced here, once, so that the late
  /// event (now for a known volume) does not announce it a second time. The first look at start
  /// announces nothing: those volumes were mounted before the plugin ran.
  private func reconcile(announcesNew: Bool) {
    guard !isStopped else { return }
    lastRefresh = clock.now()
    let current = Dictionary(
      source.mountedVolumes(includingNetworkCapacity: preferences.includesNetworkVolumes)
        .map { ($0.mountPath, $0) },
      uniquingKeysWith: { first, _ in first }
    )
    for path in mounted.keys where current[path] == nil {
      removeVolume(at: path)
    }
    for path in current.keys.sorted() {
      guard let volume = current[path], mounted[path] != volume else { continue }
      let isNew = mounted[path] == nil
      mounted[path] = volume
      if isNew && announcesNew { announceConnection(of: volume) }
    }
  }

  /// Called when the tab is shown. Reads capacities again unless that happened a moment ago.
  func refreshIfStale() {
    guard !isStopped else { return }
    guard clock.now().timeIntervalSince(lastRefresh) >= Self.refreshInterval else { return }
    reconcile(announcesNew: true)
  }

  private func removeVolume(at path: String) {
    mounted[path] = nil
    if ejectTasks[path] == nil { ejectStates[path] = nil }
    endActivity(DiskActivities.connectedKey(path))
  }

  // MARK: Eject

  /// Asks macOS to unmount and eject `volume`, without forcing. The result is `ejectStates` while
  /// it runs, then `notice` and a Live Activity on success or the failure text on the row.
  func eject(_ volume: DiskVolume) {
    let path = volume.mountPath
    // Only what the list offers can be ejected, never the boot volume or an internal disk.
    guard !isStopped, let volume = mounted[path],
      DiskFilter.shouldList(volume, preferences: preferences), ejectTasks[path] == nil
    else { return }
    ejectStates[path] = .ejecting
    clearNotice()
    ejectTasks[path] = context.run { [weak self, ejector] in
      let outcome: DiskEjectOutcome
      do {
        try await ejector.eject(mountPath: path)
        outcome = .safeToRemove
      } catch is CancellationError {
        return
      } catch {
        outcome = .failure(from: error)
      }
      guard !Task.isCancelled, let self, !isStopped else { return }
      finishEject(of: volume, outcome: outcome)
    }
  }

  private func finishEject(of volume: DiskVolume, outcome: DiskEjectOutcome) {
    let path = volume.mountPath
    ejectTasks[path] = nil
    ejectStates[path] = nil
    switch outcome {
    case .safeToRemove:
      mounted[path] = nil
      endActivity(DiskActivities.connectedKey(path))
      setNotice(
        DiskEjectNotice(
          volumeName: volume.displayName, text: L10n.string("Safe to remove"), isSuccess: true))
      show(
        DiskActivities.safeToRemove(volume), key: DiskActivities.ejectedKey(volume),
        duration: Self.ejectedActivityDuration)
    case .failed(let message):
      if mounted[path] != nil {
        ejectStates[path] = .failed(message)
        // The volume may have changed (or half-unmounted); look again.
        reconcile(announcesNew: true)
      }
      if mounted[path] == nil {
        setNotice(
          DiskEjectNotice(volumeName: volume.displayName, text: message, isSuccess: false))
      }
    }
  }

  /// Hides a failure message from a row.
  func dismissFailure(of volume: DiskVolume) {
    if case .failed = ejectStates[volume.mountPath] {
      ejectStates[volume.mountPath] = nil
    }
  }

  private func setNotice(_ newNotice: DiskEjectNotice) {
    noticeTask?.cancel()
    notice = newNotice
    guard newNotice.isSuccess else {
      noticeTask = nil
      return
    }
    noticeTask = context.run { [weak self, clock] in
      do {
        try await clock.sleep(Self.noticeDuration)
      } catch {
        return
      }
      guard !Task.isCancelled, let self else { return }
      noticeTask = nil
      notice = nil
    }
  }

  func clearNotice() {
    noticeTask?.cancel()
    noticeTask = nil
    notice = nil
  }

  // MARK: Live Activities

  private func announceConnection(of volume: DiskVolume) {
    guard preferences.showsConnectActivity,
      DiskFilter.shouldList(volume, preferences: preferences),
      visibleCount(prefix: DiskActivities.connectedPrefix) < Self.maxVisibleAnnouncements
    else { return }
    show(
      DiskActivities.connected(volume), key: DiskActivities.connectedKey(volume),
      duration: Self.connectActivityDuration)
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
      guard let self, !self.isStopped, showing[key]?.generation == generation else { return }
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

  // MARK: Lifecycle

  /// Releases the observation, every task and every activity. Nothing is delivered afterwards.
  func stop() {
    guard !isStopped else { return }
    isStopped = true
    observation?.cancel()
    observation = nil
    for task in ejectTasks.values {
      task.cancel()
    }
    ejectTasks.removeAll()
    ejectStates.removeAll()
    noticeTask?.cancel()
    noticeTask = nil
    notice = nil
    for key in Array(showing.keys) {
      endActivity(key)
    }
    mounted.removeAll()
  }

  private func savePreferences() {
    do {
      try context.setPreference(preferences, forKey: Self.preferencesKey)
    } catch PluginContextError.inactive {
      // A settings view can outlive the plugin by one update; its last write is obsolete.
    } catch {
      assertionFailure("DiskPreferences must always be encodable: \(error)")
    }
  }
}
