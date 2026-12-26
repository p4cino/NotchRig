import Foundation
import NotchPluginSDK
import Observation

/// SCAFFOLD: the module owner replaces this with the real model (see the plan, section A and D).
@Observable
@MainActor
final class SystemMonitorModel {
  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let provider: any SystemMetricsProvider
  @ObservationIgnored private let clock: MonitorClock
  @ObservationIgnored private var isStopped = false

  init(context: PluginContext, provider: any SystemMetricsProvider, clock: MonitorClock) {
    self.context = context
    self.provider = provider
    self.clock = clock
  }

  /// Called by the view's `onAppear`. `id` identifies the view instance.
  func viewDidAppear(_ id: UUID) {
    guard !isStopped else { return }
  }

  /// Called by the view's `onDisappear`.
  func viewDidDisappear(_ id: UUID) {
    guard !isStopped else { return }
  }

  func stop() {
    isStopped = true
  }
}
