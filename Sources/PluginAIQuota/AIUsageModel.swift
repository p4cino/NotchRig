import Foundation
import NotchPluginSDK
import Observation

/// The "Usage" half of the AI Quota tab: the state of the scan, the report, and what the user
/// picked to look at.
///
/// Nothing runs until the user turned tracking on, and then only when they open the tab or press
/// Refresh: there is no timer. A scan runs in `UsageService`, off the main actor, in capped passes;
/// this model repeats a pass while files are left, so the notch is never blocked.
@Observable
@MainActor
final class AIUsageModel {
  enum Phase: Equatable {
    /// Tracking is off. Nothing has been read.
    case disabled
    case idle
    case scanning
    case ready
    case failed(String)
  }

  /// A report younger than this is not scanned again when the tab opens.
  static let staleAfter: TimeInterval = 60
  /// With online prices on, a refresh also fetches the table when the last one is older than this.
  static let priceStaleAfter: TimeInterval = 86_400
  /// A bound on passes, so a source that never reports "done" cannot loop forever.
  static let maximumPasses = 1_000

  private(set) var settings: AIUsageSettings
  private(set) var phase: Phase
  private(set) var report: UsageReport?
  private(set) var summary = UsageSummary()
  /// What happened to the last price refresh, for Settings.
  private(set) var priceNotice: String?
  var period = UsagePeriod.week {
    didSet { if period != oldValue { rebuildSummary() } }
  }
  /// `nil` shows every source.
  var sourceFilter: UsageSourceID? {
    didSet { if sourceFilter != oldValue { rebuildSummary() } }
  }

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let service: UsageService?
  @ObservationIgnored private let clock: QuotaClock
  @ObservationIgnored private let makeCalendar: @Sendable () -> Calendar
  @ObservationIgnored private var task: Task<Void, Never>?
  /// The wipe that turning tracking off asked for. The next scan waits for it, so a scan that
  /// follows at once can never be wiped by it.
  @ObservationIgnored private var resetTask: Task<Void, Never>?
  @ObservationIgnored private var generation: UInt64 = 0
  @ObservationIgnored private var isShutDown = false

  init(
    context: PluginContext, service: UsageService?, settings: AIUsageSettings, clock: QuotaClock,
    calendar: @escaping @Sendable () -> Calendar = { Calendar.autoupdatingCurrent }
  ) {
    self.context = context
    self.service = service
    self.settings = settings
    self.clock = clock
    makeCalendar = calendar
    phase = settings.tracksLocalUsage ? .idle : .disabled
  }

  /// A scan is in flight.
  var isScanning: Bool { phase == .scanning }

  /// The sources the filter can pick from.
  var sources: [UsageSourceID] { UsageSourceID.allCases }

  // MARK: Actions

  /// Called when the tab appears: scans only if tracking is on and the report is old.
  func viewAppeared() {
    guard settings.tracksLocalUsage, !isShutDown, phase != .scanning else { return }
    if let report, clock.now().timeIntervalSince(report.generatedAt) < Self.staleAfter { return }
    startScan(refreshingPrices: false)
  }

  /// The Refresh button. It also refreshes prices when the user allowed that and they are old.
  func refresh() {
    guard settings.tracksLocalUsage, !isShutDown else { return }
    startScan(refreshingPrices: shouldRefreshPrices())
  }

  /// The "Refresh prices now" button of Settings. Only with online prices on.
  func refreshPricesNow() {
    guard settings.tracksLocalUsage, settings.refreshesPricesOnline, !isShutDown else { return }
    startScan(refreshingPrices: true)
  }

  /// Takes the settings the user changed.
  func apply(_ new: AIUsageSettings) {
    guard new != settings, !isShutDown else { return }
    let old = settings
    settings = new
    if !new.tracksLocalUsage {
      // Turning tracking off forgets what was read, so nothing of another app's data stays here.
      stopTask()
      report = nil
      summary = UsageSummary()
      phase = .disabled
      if old.tracksLocalUsage { forgetCache() }
      return
    }
    if !old.tracksLocalUsage {
      startScan(refreshingPrices: new.refreshesPricesOnline)
    } else if new.refreshesPricesOnline, !old.refreshesPricesOnline {
      startScan(refreshingPrices: true)
    } else if new.retentionDays != old.retentionDays || new.aliases != old.aliases {
      // New prices or a new window need no file: the cache already has the records.
      if phase != .scanning { rebuildReport() }
    }
  }

  func shutDown() {
    isShutDown = true
    stopTask()
  }

  // MARK: Scanning

  private func shouldRefreshPrices() -> Bool {
    guard settings.refreshesPricesOnline else { return false }
    guard let refreshed = report?.pricesRefreshedAt else { return true }
    return clock.now().timeIntervalSince(refreshed) > Self.priceStaleAfter
  }

  private func startScan(refreshingPrices: Bool) {
    guard let service, !isShutDown else { return }
    stopTask()
    let generation = generation
    phase = .scanning
    task = context.run { [weak self] in
      await self?.run(service, generation: generation, refreshingPrices: refreshingPrices)
    }
  }

  private func stopTask() {
    generation &+= 1
    task?.cancel()
    task = nil
    if phase == .scanning { phase = settings.tracksLocalUsage ? .idle : .disabled }
  }

  private func isCurrent(_ generation: UInt64) -> Bool {
    !isShutDown && context.isActive && self.generation == generation
  }

  private func run(_ service: UsageService, generation: UInt64, refreshingPrices: Bool) async {
    if let pending = resetTask {
      await pending.value
      // A newer wipe, asked for while this one was awaited, stays for its own scan.
      if resetTask == pending { resetTask = nil }
    }
    if refreshingPrices { await refreshPrices(service, generation: generation) }
    guard isCurrent(generation) else { return }
    do {
      for pass in 0..<Self.maximumPasses {
        let report = try await service.scan(
          settings: settings, now: clock.now(), calendar: makeCalendar(), newScan: pass == 0)
        guard isCurrent(generation) else { return }
        self.report = report
        rebuildSummary()
        guard report.pendingFiles > 0 else { break }
        // Lets the interface and other work in between: a pass is capped, but it still blocks.
        await Task.yield()
      }
      // An alias or the retention may have changed while the files were read.
      await recompute(service, generation: generation)
      guard isCurrent(generation) else { return }
      phase = .ready
    } catch is CancellationError {
      return
    } catch {
      guard isCurrent(generation) else { return }
      phase = .failed(L10n.string("The usage could not be read."))
    }
  }

  /// The report again from the cache, with the current settings. It keeps the time and the source
  /// states of the last scan: nothing was read, so nothing became fresher.
  private func recompute(_ service: UsageService, generation: UInt64) async {
    guard let previous = report else { return }
    // An edit that lands while the report is computed is applied by one more round.
    for _ in 0..<5 {
      let used = settings
      var fresh = await service.report(
        settings: used, now: clock.now(), calendar: makeCalendar())
      guard isCurrent(generation) else { return }
      fresh.generatedAt = previous.generatedAt
      fresh.sourceStatus = previous.sourceStatus
      fresh.pendingFiles = previous.pendingFiles
      fresh.failedFiles = previous.failedFiles
      report = fresh
      rebuildSummary()
      if settings == used { return }
    }
  }

  private func refreshPrices(_ service: UsageService, generation: UInt64) async {
    do {
      try await service.refreshPrices(now: clock.now())
      guard isCurrent(generation) else { return }
      priceNotice = L10n.string("Prices refreshed.")
    } catch is CancellationError {
      return
    } catch {
      guard isCurrent(generation) else { return }
      // The scan still runs, with the prices that were already there.
      priceNotice =
        (error as? UsagePriceRefreshError)?.description ?? L10n.string("Prices were not updated.")
    }
  }

  /// After an alias or the retention changed while no scan runs.
  private func rebuildReport() {
    guard let service, report != nil, !isShutDown else { return }
    // A newer edit replaces an older one that has not finished.
    generation &+= 1
    task?.cancel()
    let generation = generation
    task = context.run { [weak self] in
      await self?.recompute(service, generation: generation)
    }
  }

  private func forgetCache() {
    guard let service else { return }
    let previous = resetTask
    resetTask = Task {
      await previous?.value
      await service.reset()
    }
  }

  private func rebuildSummary() {
    guard let report else {
      summary = UsageSummary()
      return
    }
    summary = UsageSummary.make(
      report.aggregation, period: period, sources: sourceFilter.map { [$0] }, now: clock.now(),
      calendar: makeCalendar())
  }

  // MARK: What the view shows

  /// A source that exists but could not be read, in words for the footer. `nil` when all is well.
  var problem: String? {
    guard let report else { return nil }
    let titles = report.sourceStatus.sorted { $0.key.rawValue < $1.key.rawValue }
      .compactMap { source, status -> String? in
        switch status {
        case .accessDenied: L10n.format("%@ cannot be read: access denied.", source.title)
        case .unreadable: L10n.format("%@ could not be read just now.", source.title)
        case .ready, .notInstalled: nil
        }
      }
    return titles.first
  }

  /// Why the table is empty, when there is a reason the user can act on.
  var emptyReason: String? {
    guard phase == .ready || phase == .idle, summary.isEmpty, let report else { return nil }
    let statuses = report.sourceStatus.filter { sourceFilter == nil || $0.key == sourceFilter }
    if statuses.values.contains(.accessDenied) {
      return L10n.string("Notch Hub cannot read the data folder of an AI tool.")
    }
    if !statuses.isEmpty, statuses.values.allSatisfy({ $0 == .notInstalled }) {
      return L10n.string("No supported AI tool was found on this Mac.")
    }
    return L10n.string("No usage in this period.")
  }
}
