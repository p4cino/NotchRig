import Foundation
import NotchPluginSDK
import Observation

/// Whether the plugin may look into the Downloads folder.
enum DownloadsAccess: Hashable, Sendable {
  /// The user has not pressed Connect. The folder has not been touched.
  case notConnected
  case granted
  /// macOS refuses. Only System Settings can change this.
  case denied
  /// The folder is missing or went away.
  case unavailable

  /// True when pressing a button can still change something.
  var canConnect: Bool { self != .granted }
}

/// A file that finished downloading in this session. Lives in memory only.
struct RecentDownload: Hashable, Identifiable, Sendable {
  let id: Int
  let name: String
  let size: Int64?
  /// The file was moved, renamed or deleted after it finished.
  var isMissing = false
}

/// The downloads in progress, the files that just finished and the Live Activities that show them.
///
/// Nothing touches the Downloads folder until the user presses Connect. After that the model holds
/// one folder watch. While at least one download runs it also holds one sleeping task that reads
/// the sizes once a second (a file that only grows raises no folder event); with nothing to
/// download there is no task at all. Every Live Activity ends by itself.
@Observable
@MainActor
final class DownloadsModel {
  static let preferencesKey = "preferences"
  static let connectCommandKey = "downloads.connect"
  /// How many finished files the expanded view remembers.
  static let maxRecent = 5
  /// The pace of the size reads: the documented exception to "no idle polling".
  static let tickInterval: TimeInterval = 1
  /// Unexpected read errors in a row before the model gives up on the folder.
  static let maxFailures = 5
  static let privacySettings = URL(
    string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")

  private(set) var access = DownloadsAccess.notConnected
  private(set) var isConnecting = false
  /// In progress and not paused, oldest first.
  private(set) var downloads: [TrackedDownload] = []
  /// Finished in this session, oldest first.
  private(set) var recent: [RecentDownload] = []
  var preferences: DownloadsPreferences {
    didSet {
      guard preferences != oldValue else { return }
      savePreferences()
    }
  }

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let folder: any DownloadsFolder
  @ObservationIgnored private let clock: DownloadsClock
  @ObservationIgnored private let open: @MainActor @Sendable (URL) -> Void
  @ObservationIgnored private let revealInFinder: @MainActor @Sendable (URL) -> Void
  @ObservationIgnored private var watch: (any FolderWatch)?
  @ObservationIgnored private var scanTask: Task<Void, Never>?
  @ObservationIgnored private var tickTask: Task<Void, Never>?
  @ObservationIgnored private var requestTask: Task<Void, Never>?
  @ObservationIgnored private var expiries: [Int: Task<Void, Never>] = [:]
  @ObservationIgnored private var tracker = DownloadsTracker()
  /// Finished files whose Live Activity is still up, oldest first.
  @ObservationIgnored private var liveFinished: [Int] = []
  @ObservationIgnored private var published: [String: LiveActivity] = [:]
  @ObservationIgnored private var commandSignature: [String] = []
  @ObservationIgnored private var needsRescan = false
  @ObservationIgnored private var failures = 0
  /// A read failed for an unknown reason and is retried at the next tick, even with no download.
  @ObservationIgnored private var isRetrying = false
  /// Bumped whenever the watch is replaced or torn down, so that a late event or scan is dropped.
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var isStopped = false

  init(
    context: PluginContext,
    folder: any DownloadsFolder,
    clock: DownloadsClock,
    open: @escaping @MainActor @Sendable (URL) -> Void,
    reveal: @escaping @MainActor @Sendable (URL) -> Void
  ) {
    self.context = context
    self.folder = folder
    self.clock = clock
    self.open = open
    self.revealInFinder = reveal
    preferences = context.preference(forKey: Self.preferencesKey) ?? DownloadsPreferences()
    // Deliberately nothing else: the folder stays untouched until the user presses Connect.
    refreshCommands()
  }

  // MARK: Access

  /// The user asked to use the Downloads folder: asks macOS, or checks again after a change made in
  /// System Settings (macOS shows its prompt only once).
  func connect() {
    guard !isStopped, !isConnecting, access.canConnect else { return }
    isConnecting = true
    requestTask = context.run { [weak self, context, folder] in
      var status = DownloadsFolderStatus.denied
      do {
        _ = try await context.requestAccess(to: .downloadsFolder) {
          status = await folder.requestAccess()
          return status == .granted
        }
      } catch {
        // The plugin was disabled while the prompt was open.
        return
      }
      guard !Task.isCancelled, let self, !isStopped else { return }
      isConnecting = false
      requestTask = nil
      switch status {
      case .granted: beginWatching()
      case .denied: access = .denied
      case .missing: access = .unavailable
      }
      refreshCommands()
    }
  }

  func openPrivacySettings() {
    guard !isStopped else { return }
    Self.privacySettings.map(open)
  }

  private func beginWatching() {
    guard watch == nil, !isStopped else { return }
    generation += 1
    let current = generation
    do {
      watch = try folder.watch { [weak self] change in
        self?.handle(change, generation: current)
      }
    } catch DownloadsFolderError.accessDenied {
      access = .denied
      return
    } catch {
      access = .unavailable
      return
    }
    access = .granted
    failures = 0
    requestScan()
  }

  /// Releases the watch and everything that depends on it, and takes every activity down.
  private func tearDownWatching() {
    generation += 1
    watch?.cancel()
    watch = nil
    scanTask?.cancel()
    scanTask = nil
    tickTask?.cancel()
    tickTask = nil
    for task in expiries.values {
      task.cancel()
    }
    expiries.removeAll()
    liveFinished.removeAll()
    recent.removeAll()
    tracker = DownloadsTracker()
    needsRescan = false
    failures = 0
    isRetrying = false
    syncActivities()
  }

  /// The folder cannot be used any more.
  private func fail(_ newAccess: DownloadsAccess) {
    tearDownWatching()
    access = newAccess
    refreshCommands()
  }

  private func handle(_ change: FolderChange, generation current: Int) {
    guard !isStopped, current == generation, watch != nil else { return }
    switch change {
    case .entries: requestScan()
    case .folderUnavailable: fail(.unavailable)
    }
  }

  // MARK: Scanning

  /// Reads the whole folder. A scan in flight is asked to run once more, so that a burst of events
  /// costs at most one extra scan and results never apply out of order.
  private func requestScan() {
    guard watch != nil, !isStopped else { return }
    if scanTask != nil {
      needsRescan = true
    } else {
      startScan(.fullScan)
    }
  }

  private func tick() {
    guard watch != nil, !isStopped, scanTask == nil else { return }
    startScan(isRetrying || !tracker.needsTick ? .fullScan : tracker.tickPlan)
  }

  private func startScan(_ firstPlan: TickPlan) {
    guard firstPlan != .nothing else { return }
    let current = generation
    scanTask = context.run { [weak self, folder] in
      var plan = firstPlan
      while let self {
        needsRescan = false
        let entries: [FolderEntry]
        do {
          entries = try await folder.read(only: plan.names)
        } catch {
          guard !Task.isCancelled, current == generation, !isStopped else { return }
          scanTask = nil
          handleReadError(error)
          return
        }
        guard !Task.isCancelled, current == generation, !isStopped else { return }
        failures = 0
        isRetrying = false
        apply(entries, plan: plan)
        guard needsRescan else { break }
        plan = .fullScan
      }
      guard let self, current == generation else { return }
      scanTask = nil
      updateTick()
    }
  }

  private func apply(_ entries: [FolderEntry], plan: TickPlan) {
    let now = clock.now()
    switch plan {
    case .fullScan:
      record(tracker.apply(entries, now: now))
    case .sizes:
      // A partial file that is gone can only be explained by a look at the whole folder.
      if tracker.refresh(entries, now: now) {
        needsRescan = true
      }
    case .nothing:
      break
    }
    syncActivities()
  }

  private func handleReadError(_ error: any Error) {
    switch (error as? DownloadsFolderError) ?? .failed {
    case .accessDenied:
      fail(.denied)
    case .missing:
      fail(.unavailable)
    case .failed:
      // Usually temporary: keep what is known and look again at the next tick or event.
      failures += 1
      isRetrying = true
      if failures >= Self.maxFailures {
        fail(.unavailable)
      } else {
        updateTick()
      }
    }
  }

  // MARK: The once-per-second read

  /// Runs only while a download is in progress. It reads sizes, never decides anything.
  private func updateTick() {
    guard watch != nil, !isStopped, tracker.needsTick || isRetrying else {
      tickTask?.cancel()
      tickTask = nil
      return
    }
    guard tickTask == nil else { return }
    let current = generation
    tickTask = context.run { [weak self, clock] in
      while !Task.isCancelled {
        do {
          try await clock.sleep(Self.tickInterval)
        } catch {
          return
        }
        guard let self, !isStopped, current == generation else { return }
        tick()
      }
    }
  }

  // MARK: Finished downloads

  private func record(_ events: [TrackerEvent]) {
    for event in events {
      guard case .finished(let id, let name, let size) = event else { continue }
      recent.append(RecentDownload(id: id, name: name, size: size))
      liveFinished.append(id)
      scheduleExpiry(of: id)
    }
    while recent.count > Self.maxRecent {
      let removed = recent.removeFirst()
      forget(removed.id)
    }
  }

  /// Ends the finished activity after the configured delay. The file stays in `recent`.
  private func scheduleExpiry(of id: Int) {
    let seconds = TimeInterval(preferences.finishedDisplaySeconds)
    expiries[id]?.cancel()
    expiries[id] = context.run { [weak self, clock] in
      do {
        try await clock.sleep(seconds)
      } catch {
        return
      }
      guard let self, !isStopped, expiries[id] != nil else { return }
      expiries[id] = nil
      liveFinished.removeAll { $0 == id }
      syncActivities()
    }
  }

  private func forget(_ id: Int) {
    expiries.removeValue(forKey: id)?.cancel()
    liveFinished.removeAll { $0 == id }
  }

  /// Removes one finished file from the list (and its activity), not from the disk.
  func dismiss(_ id: Int) {
    guard !isStopped else { return }
    recent.removeAll { $0.id == id }
    forget(id)
    syncActivities()
  }

  func clearRecent() {
    guard !isStopped else { return }
    for item in recent {
      forget(item.id)
    }
    recent.removeAll()
    syncActivities()
  }

  // MARK: Reveal and drag

  /// The file's URL, only if it is still there. A file that is gone is marked missing, so that it
  /// is not offered again.
  func availableURL(for id: Int) -> URL? {
    guard !isStopped, let item = recent.first(where: { $0.id == id }) else { return nil }
    guard folder.exists(item.name) else {
      markMissing(id)
      return nil
    }
    return folder.url(for: item.name)
  }

  /// Where a finished file is, or was. Does not check that it exists.
  func fileLocation(of item: RecentDownload) -> URL {
    folder.url(for: item.name)
  }

  func reveal(_ id: Int) {
    guard let url = availableURL(for: id) else { return }
    revealInFinder(url)
  }

  /// Looks again at which finished files still exist, for when the expanded view appears.
  func refreshAvailability() {
    guard !isStopped, access == .granted else { return }
    for item in recent {
      let isMissing = !folder.exists(item.name)
      if isMissing != item.isMissing { setMissing(item.id, isMissing) }
    }
  }

  private func markMissing(_ id: Int) {
    setMissing(id, true)
  }

  private func setMissing(_ id: Int, _ isMissing: Bool) {
    guard let index = recent.firstIndex(where: { $0.id == id }) else { return }
    recent[index].isMissing = isMissing
  }

  // MARK: Live Activities and commands

  /// Publishes what the planner decides and ends what it dropped. Unchanged activities are not
  /// published again.
  private func syncActivities() {
    downloads = tracker.visible
    let finished = liveFinished.compactMap { id in
      recent.first { $0.id == id }.map { FinishedDownload(id: $0.id, name: $0.name, size: $0.size) }
    }
    let planned = DownloadActivityPlanner.plan(downloads: downloads, finished: finished)
    // Commands first: an activity's button must find its command when it appears.
    refreshCommands(
      revealable: planned.compactMap { activity in
        finished.first { DownloadActivityPlanner.finishedKey($0.id) == activity.key }
      })
    let keys = Set(planned.map(\.key))
    for key in published.keys.sorted() where !keys.contains(key) {
      published[key] = nil
      context.endActivity(key: key)
    }
    for activity in planned where published[activity.key] != activity {
      published[activity.key] = activity
      context.publish(activity)
    }
  }

  private func refreshCommands(revealable: [FinishedDownload]? = nil) {
    var commands: [PluginCommand] = []
    if access.canConnect {
      commands.append(
        PluginCommand(
          key: Self.connectCommandKey,
          title: access == .denied
            ? L10n.string("Check Downloads Access Again")
            : L10n.string("Connect Downloads Folder"),
          keywords: ["download", "progress", "permission", "files"],
          systemImage: DownloadActivityPlanner.symbol
        ) { [weak self] in
          self?.connect()
        })
    }
    let revealable = revealable ?? currentlyRevealable
    for item in revealable {
      let id = item.id
      commands.append(
        PluginCommand(
          key: DownloadActivityPlanner.revealCommandKey(id),
          title: L10n.format("Reveal “%@” in Finder", item.name),
          keywords: ["download", "finder", "show"],
          systemImage: "magnifyingglass"
        ) { [weak self] in
          self?.reveal(id)
        })
    }
    let signature = commands.map { "\($0.key)|\($0.title)" }
    guard signature != commandSignature else { return }
    commandSignature = signature
    context.setCommands(commands)
  }

  private var currentlyRevealable: [FinishedDownload] {
    published.keys.compactMap { key in
      recent.first { DownloadActivityPlanner.finishedKey($0.id) == key }
        .map { FinishedDownload(id: $0.id, name: $0.name, size: $0.size) }
    }
  }

  // MARK: Lifecycle

  /// Releases the watch, every task and every activity. Nothing is delivered afterwards.
  func stop() {
    guard !isStopped else { return }
    isStopped = true
    requestTask?.cancel()
    requestTask = nil
    isConnecting = false
    tearDownWatching()
  }

  private func savePreferences() {
    do {
      try context.setPreference(preferences, forKey: Self.preferencesKey)
    } catch PluginContextError.inactive {
      // A settings view can outlive the plugin by one update; its last write is obsolete.
    } catch {
      assertionFailure("DownloadsPreferences must always be encodable: \(error)")
    }
  }
}

extension TickPlan {
  /// The names to read, or `nil` for the whole folder.
  fileprivate var names: [String]? {
    if case .sizes(let names) = self { return names }
    return nil
  }
}
