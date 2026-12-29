import Foundation
import NotchPluginSDK
import Observation

/// Live system metrics, overload alerts and their Live Activity.
///
/// One task samples the system, and only when something needs it: the fast loop runs while the
/// view is on screen, a slow one only while an alert rule is enabled, and nothing runs otherwise.
/// The deriver and the detectors live here rather than in the task, so restarting the loop for a
/// new plan keeps counters and pending streaks valid.
@Observable
@MainActor
final class SystemMonitorModel {
  static let preferencesKey = "preferences"
  static let activityKey = "overload"
  static let dismissCommandKey = "dismiss-overload"
  static let thermalActivityKey = "thermal-pressure"
  static let dismissThermalCommandKey = "dismiss-thermal"
  /// Points kept per sparkline: one minute at the foreground rate.
  static let historyCapacity = 60

  /// The latest value of every metric.
  private(set) var sample = MetricSample()
  /// Used percentage history, oldest first, recorded only while the view is on screen.
  private(set) var cpuHistory = RingBuffer<Double>(capacity: historyCapacity)
  private(set) var memoryHistory = RingBuffer<Double>(capacity: historyCapacity)
  private(set) var gpuHistory = RingBuffer<Double>(capacity: historyCapacity)
  private(set) var diskHistory = RingBuffer<Double>(capacity: historyCapacity)
  /// Received plus sent bytes per second.
  private(set) var networkHistory = RingBuffer<Double>(capacity: historyCapacity)
  /// The metrics that are overloaded right now, with the percentage they were raised at.
  private(set) var overloads: [MonitorMetric: Int] = [:]
  /// Latest qualitative thermal pressure reported by the OS (event-driven, zero polling).
  private(set) var thermalState: ThermalState

  var preferences: MonitorPreferences {
    didSet {
      guard preferences != oldValue, !isStopped else { return }
      savePreferences()
      applyPreferences()
    }
  }

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let provider: any SystemMetricsProvider
  @ObservationIgnored private let clock: MonitorClock
  @ObservationIgnored private let thermalMonitor: any ThermalStateMonitoring
  @ObservationIgnored private var isStopped = false
  @ObservationIgnored private var visibleViews: Set<UUID> = []
  @ObservationIgnored private var deriver = SampleDeriver()
  @ObservationIgnored private var detectors: [MonitorMetric: OverloadDetector] = [:]
  @ObservationIgnored private var dismissed: Set<MonitorMetric> = []
  /// What the Live Activity currently shows; empty while none is published.
  @ObservationIgnored private var publishedMetrics: [MonitorMetric] = []
  @ObservationIgnored private var isThermalDismissed = false
  @ObservationIgnored private var publishedThermalState: ThermalState?
  @ObservationIgnored private var publishedCommandKeys: Set<String> = []
  @ObservationIgnored private var plan: SamplingPlan?
  @ObservationIgnored private var task: Task<Void, Never>?
  /// Bumped whenever the loop is replaced or stopped, so a stale loop can recognise itself.
  @ObservationIgnored private var generation = 0

  init(
    context: PluginContext,
    provider: any SystemMetricsProvider,
    clock: MonitorClock,
    thermalMonitor: any ThermalStateMonitoring = StaticThermalStateMonitor()
  ) {
    self.context = context
    self.provider = provider
    self.clock = clock
    self.thermalMonitor = thermalMonitor
    preferences = context.preference(forKey: Self.preferencesKey) ?? MonitorPreferences()
    thermalState = thermalMonitor.currentState
  }

  /// Arms the sampling the preferences ask for. Does no I/O unless an alert rule is enabled.
  func begin() {
    thermalState = thermalMonitor.currentState
    thermalMonitor.start { [weak self] state in
      self?.handleThermalStateChange(state)
    }
    reconcileThermalActivity()
    reconcilePlan()
  }

  /// Called by the view's `onAppear`. `id` identifies the view instance, so an old view that
  /// disappears after its replacement appeared does not switch the fast loop off.
  func viewDidAppear(_ id: UUID) {
    guard !isStopped else { return }
    visibleViews.insert(id)
    reconcilePlan()
  }

  /// Called by the view's `onDisappear`.
  func viewDidDisappear(_ id: UUID) {
    guard !isStopped else { return }
    visibleViews.remove(id)
    reconcilePlan()
  }

  /// Hides the Live Activity until the dismissed metrics clear and overload again.
  func dismissOverload() {
    guard !isStopped else { return }
    dismissed.formUnion(overloads.keys)
    publishActivity()
  }

  /// Hides the thermal pressure alert until pressure drops below serious or escalates to critical.
  func dismissThermalAlert() {
    guard !isStopped, thermalState.isElevated else { return }
    isThermalDismissed = true
    reconcileThermalActivity()
  }

  func stop() {
    guard !isStopped else { return }
    isStopped = true
    generation += 1
    task?.cancel()
    task = nil
    plan = nil
    visibleViews.removeAll()
    thermalMonitor.stop()
    publishedMetrics = []
    publishedThermalState = nil
    isThermalDismissed = false
    publishedCommandKeys = []
    context.endActivity(key: Self.activityKey)
    context.endActivity(key: Self.thermalActivityKey)
    context.setCommands([])
  }

  // MARK: Sampling

  private func reconcilePlan() {
    guard !isStopped else { return }
    let next = SamplingPolicy.plan(
      isViewVisible: !visibleViews.isEmpty, preferences: preferences)
    guard next != plan else { return }
    let previous = plan
    plan = next
    generation += 1
    task?.cancel()
    task = nil

    guard let next else { return }
    if next.mode == .foreground, previous?.mode != .foreground {
      // A sparkline never mixes one-second and five-second spacing, and the numbers of an
      // earlier visit would be misleading.
      clearHistory()
      sample = MetricSample()
    }
    let generation = generation
    task = context.run { [weak self, clock] in
      while !Task.isCancelled {
        guard let self, self.isCurrent(generation) else { return }
        self.tick(next)
        do {
          try await clock.sleep(next.interval)
        } catch {
          return
        }
      }
    }
  }

  private func isCurrent(_ generation: Int) -> Bool {
    !isStopped && generation == self.generation && context.isActive
  }

  private func tick(_ plan: SamplingPlan) {
    let now = clock.now()
    let derived = deriver.derive(
      provider.read(plan.metrics), requested: plan.metrics, at: now)
    sample.merge(derived)
    if plan.mode == .foreground {
      recordHistory(derived)
    }
    var changed = false
    for metric in MonitorMetric.alertable where plan.metrics.contains(metric) {
      let rule = preferences.rule(for: metric)
      guard rule.isEnabled, let measurement = derived.percent(for: metric) else { continue }
      let event = detectors[metric, default: OverloadDetector()].ingest(
        measurement, at: now, rule: rule, hysteresis: preferences.hysteresis,
        cooldown: TimeInterval(preferences.cooldownSeconds))
      changed = apply(event, to: metric) || changed
    }
    if changed {
      publishActivity()
    }
  }

  private func recordHistory(_ derived: MetricSample) {
    if let value = derived.cpu.value { cpuHistory.append(value) }
    if let value = derived.memory.value?.usedPercent { memoryHistory.append(value) }
    if let value = derived.gpu.value { gpuHistory.append(value) }
    if let value = derived.disk.value?.usedPercent { diskHistory.append(value) }
    if let value = derived.network.value?.total { networkHistory.append(value) }
  }

  private func clearHistory() {
    cpuHistory.removeAll()
    memoryHistory.removeAll()
    gpuHistory.removeAll()
    diskHistory.removeAll()
    networkHistory.removeAll()
  }

  // MARK: Alerts

  /// Returns whether the set of overloaded metrics changed.
  private func apply(_ event: OverloadDetector.Event?, to metric: MonitorMetric) -> Bool {
    switch event {
    case .raised(let value):
      overloads[metric] = Int(value.rounded())
      dismissed.remove(metric)
      return true
    case .cleared:
      overloads[metric] = nil
      dismissed.remove(metric)
      return true
    case nil:
      return false
    }
  }

  private func handleThermalStateChange(_ newState: ThermalState) {
    guard !isStopped, newState != thermalState else { return }
    thermalState = newState
    if !newState.isElevated || newState == .critical {
      isThermalDismissed = false
    }
    reconcileThermalActivity()
  }

  private func applyPreferences() {
    var changed = false
    for metric in MonitorMetric.alertable where !preferences.rule(for: metric).isEnabled {
      guard var detector = detectors[metric] else { continue }
      changed = apply(detector.reset(), to: metric) || changed
      detectors[metric] = detector
    }
    if changed {
      publishActivity()
    }
    if !preferences.thermalAlertEnabled {
      isThermalDismissed = false
    }
    reconcileThermalActivity()
    reconcilePlan()
  }

  /// The overloaded metrics that are not dismissed, worst first.
  private var shownMetrics: [MonitorMetric] {
    overloads.keys
      .filter { !dismissed.contains($0) }
      .sorted {
        let (left, right) = (overloads[$0] ?? 0, overloads[$1] ?? 0)
        return left != right ? left > right : $0.sortOrder < $1.sortOrder
      }
  }

  /// Keeps dismiss commands in sync for both overload and thermal activities without either
  /// clobbering the other.
  private func syncCommands() {
    var commands: [PluginCommand] = []
    var keys: Set<String> = []
    if !publishedMetrics.isEmpty {
      keys.insert(Self.dismissCommandKey)
      commands.append(
        PluginCommand(
          key: Self.dismissCommandKey,
          title: L10n.string("Dismiss System Overload Alert"),
          keywords: ["cpu", "memory", "gpu", "disk", "alert", "monitor"],
          systemImage: "xmark.circle"
        ) { [weak self] in
          self?.dismissOverload()
        })
    }
    if publishedThermalState != nil {
      keys.insert(Self.dismissThermalCommandKey)
      commands.append(
        PluginCommand(
          key: Self.dismissThermalCommandKey,
          title: L10n.string("Dismiss Thermal Pressure Alert"),
          keywords: ["thermal", "heat", "temperature", "pressure", "alert", "monitor"],
          systemImage: "xmark.circle"
        ) { [weak self] in
          self?.dismissThermalAlert()
        })
    }
    guard keys != publishedCommandKeys else { return }
    publishedCommandKeys = keys
    context.setCommands(commands)
  }

  /// Publishes only when the set of shown metrics changed, never once per sample.
  private func publishActivity() {
    guard !isStopped else { return }
    let shown = shownMetrics
    guard shown != publishedMetrics else { return }
    publishedMetrics = shown
    syncCommands()

    guard let worst = shown.first else {
      context.endActivity(key: Self.activityKey)
      return
    }
    let text =
      shown.count > 1
      ? "\(worst.shortTitle) +\(shown.count - 1)"
      : "\(worst.shortTitle) \(overloads[worst] ?? 0)%"
    context.publish(
      LiveActivity(
        key: Self.activityKey,
        title: L10n.string("System Monitor"),
        systemImage: worst.systemImage,
        content: .text(text),
        priority: .standard,
        action: LiveActivity.Action(
          title: L10n.string("Dismiss"), commandKey: Self.dismissCommandKey)
      ))
  }

  private func reconcileThermalActivity() {
    let target: ThermalState? =
      (!isStopped && preferences.thermalAlertEnabled && thermalState.isElevated
        && !isThermalDismissed) ? thermalState : nil
    guard target != publishedThermalState else { return }
    publishedThermalState = target
    syncCommands()

    if let state = target {
      context.publish(
        LiveActivity(
          key: Self.thermalActivityKey,
          title: L10n.string("Thermal Pressure"),
          systemImage: state.systemImage,
          content: .text(L10n.format("Thermal: %@", state.label)),
          priority: state == .critical ? .timeSensitive : .standard,
          action: LiveActivity.Action(
            title: L10n.string("Dismiss"), commandKey: Self.dismissThermalCommandKey)
        ))
    } else {
      context.endActivity(key: Self.thermalActivityKey)
    }
  }

  private func savePreferences() {
    do {
      try context.setPreference(preferences, forKey: Self.preferencesKey)
    } catch PluginContextError.inactive {
      // A settings view can outlive the plugin by one update; its last write is obsolete.
    } catch {
      assertionFailure("MonitorPreferences must always be encodable: \(error)")
    }
  }
}
