import Foundation
import NotchPluginSDK
import Observation

/// Live battery state, preferences and Command Palette / Live Activity integration.
@Observable
@MainActor
final class BatteryModel {
  static let preferencesKey = "preferences"
  static let activityKey = "status"
  static let refreshCommandKey = "battery.refresh"

  private(set) var snapshot: BatterySnapshot
  var preferences: BatteryPreferences {
    didSet {
      guard preferences != oldValue else { return }
      savePreferences()
      publishActivity()
    }
  }

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let provider: any BatteryProvider
  @ObservationIgnored private var isStopped = false

  init(context: PluginContext, provider: any BatteryProvider) {
    self.context = context
    self.provider = provider
    preferences = context.preference(forKey: Self.preferencesKey) ?? BatteryPreferences()
    snapshot = provider.readSnapshot()
    provider.startObserving { [weak self] in
      self?.refresh()
    }
    publishActivity()
    context.setCommands([
      PluginCommand(
        key: Self.refreshCommandKey,
        title: L10n.string("Refresh Battery Status"),
        keywords: ["power", "charge", "percent"],
        systemImage: "battery.100percent"
      ) { [weak self] in
        self?.refresh()
      }
    ])
  }

  func refresh() {
    guard !isStopped, context.isActive else { return }
    snapshot = provider.readSnapshot()
    publishActivity()
  }

  func stop() {
    guard !isStopped else { return }
    isStopped = true
    provider.stopObserving()
    context.endActivity(key: Self.activityKey)
  }

  private func publishActivity() {
    guard !isStopped, context.isActive else { return }
    guard snapshot.hasBattery, preferences.visibility != .never else {
      context.endActivity(key: Self.activityKey)
      return
    }
    let isLow = snapshot.isLowBattery(threshold: preferences.lowBatteryThreshold)
    if preferences.visibility == .whenChargingOrLow,
      !(snapshot.isCharging || snapshot.isLowPowerMode || isLow)
    {
      context.endActivity(key: Self.activityKey)
      return
    }

    let percentage = snapshot.percentage ?? 0
    let priority: LiveActivityPriority =
      if snapshot.isCriticalBattery {
        .timeSensitive
      } else if isLow {
        .standard
      } else {
        .ambient
      }
    let label =
      snapshot.isLowPowerMode && !snapshot.isCharging
      ? L10n.format("%lld%% LPM", percentage) : "\(percentage)%"
    context.publish(
      LiveActivity(
        key: Self.activityKey,
        title: L10n.string("Battery"),
        systemImage: snapshot.systemImage,
        content: .text(label),
        priority: priority,
        relevantContexts: [.focus, .development]
      ))
  }

  private func savePreferences() {
    do {
      try context.setPreference(preferences, forKey: Self.preferencesKey)
    } catch PluginContextError.inactive {
      // A settings view can outlive the plugin by one update; its last write is obsolete.
    } catch {
      assertionFailure("BatteryPreferences must always be encodable: \(error)")
    }
  }
}
