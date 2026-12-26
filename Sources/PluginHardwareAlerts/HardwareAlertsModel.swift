import Foundation
import NotchPluginSDK
import Observation

/// SCAFFOLD: the module owner replaces this with the real model (see the plan, sections B and D).
@Observable
@MainActor
final class HardwareAlertsModel {
  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let source: any HardwareEventSource
  @ObservationIgnored private let clock: AlertClock
  @ObservationIgnored private var isStopped = false

  init(context: PluginContext, source: any HardwareEventSource, clock: AlertClock) {
    self.context = context
    self.source = source
    self.clock = clock
  }

  /// Registers observers. Called once from `start()`.
  func begin() {}

  func stop() {
    isStopped = true
    source.stop()
  }
}
