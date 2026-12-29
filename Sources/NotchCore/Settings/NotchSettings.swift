import Foundation
import NotchPluginSDK
import Observation

/// Look of the expanded notch and of the pill on displays without a notch.
public enum NotchTheme: String, CaseIterable, Codable, Sendable {
  case liquidGlass
  case classicBlack
}

/// How the user opens the collapsed notch.
public enum NotchTriggerMode: String, CaseIterable, Codable, Sendable {
  case hoverAndClick
  case clickOnly
}

/// User preferences owned by the core. Every change is persisted immediately.
@Observable
@MainActor
public final class NotchSettings {
  public struct Values: Equatable, Codable, Sendable {
    public var theme = NotchTheme.liquidGlass
    /// How dark the Liquid Glass theme is, `0` (clear, like a macOS widget) to `1` (nearly black).
    /// Settings stored before this existed decode to the default, so they get the widget look too.
    public var glassDarkness = NotchGlassStyle.defaultDarkness {
      didSet { glassDarkness = NotchGlassStyle.clamped(glassDarkness) }
    }
    public var displayPolicy = DisplayPolicy.followActiveDisplay
    public var triggerMode = NotchTriggerMode.hoverAndClick
    public var hoverOpenDelay: TimeInterval = HoverStateMachine.Timing.enterDwell {
      didSet {
        hoverOpenDelay = Self.clampedDelay(
          hoverOpenDelay,
          in: hoverOpenDelayRange,
          default: HoverStateMachine.Timing.enterDwell
        )
      }
    }
    public var hoverCloseDelay: TimeInterval = HoverStateMachine.Timing.exitGrace {
      didSet {
        hoverCloseDelay = Self.clampedDelay(
          hoverCloseDelay,
          in: hoverCloseDelayRange,
          default: HoverStateMachine.Timing.exitGrace
        )
      }
    }
    public var isHiddenFromScreenCapture = false
    public var visibleActivityLimit = 2 {
      didSet { visibleActivityLimit = Self.clampedLimit(visibleActivityLimit) }
    }
    /// User-defined plugin tie-breaking order for Live Activities with equal priority and Smart
    /// Context relevance. Earlier plugins win ties; unlisted plugins rank after listed ones.
    public var activityPriorityOrder: [PluginID] = [] {
      didSet {
        activityPriorityOrder = Self.normalizedPriorityOrder(activityPriorityOrder)
      }
    }
    public var commandPaletteShortcut: GlobalShortcut? {
      didSet {
        commandPaletteShortcut = Self.sanitizedShortcut(commandPaletteShortcut)
      }
    }
    /// Explicit user choices only, so changing a plugin's default still reaches users who never
    /// touched its toggle.
    var pluginOverrides: [String: Bool] = [:]
    /// How the first-run onboarding ended, or `nil` if it never did. Settings that were stored
    /// before this field existed read as `nil` too, see `NotchSettings.needsOnboarding`.
    public var onboardingStatus: OnboardingStatus?
    /// Per-display overrides keyed by `DisplayMetrics.stableID`. Entries of displays that are not
    /// connected stay, so they apply again when the display returns. Empty means every display uses
    /// the global settings above.
    public var displayConfigurations: [String: DisplayConfiguration] = [:]

    public init() {}

    /// Tolerates missing and unknown values, so settings survive upgrades and downgrades.
    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      let defaults = Self()
      func read<Value: Decodable>(_ key: CodingKeys, or fallback: Value) -> Value {
        (try? container.decodeIfPresent(Value.self, forKey: key)) ?? fallback
      }
      theme = read(.theme, or: defaults.theme)
      glassDarkness = NotchGlassStyle.clamped(read(.glassDarkness, or: defaults.glassDarkness))
      displayPolicy = read(.displayPolicy, or: defaults.displayPolicy)
      triggerMode = read(.triggerMode, or: defaults.triggerMode)
      hoverOpenDelay = Self.clampedDelay(
        read(.hoverOpenDelay, or: defaults.hoverOpenDelay),
        in: hoverOpenDelayRange,
        default: HoverStateMachine.Timing.enterDwell
      )
      hoverCloseDelay = Self.clampedDelay(
        read(.hoverCloseDelay, or: defaults.hoverCloseDelay),
        in: hoverCloseDelayRange,
        default: HoverStateMachine.Timing.exitGrace
      )
      isHiddenFromScreenCapture = read(
        .isHiddenFromScreenCapture, or: defaults.isHiddenFromScreenCapture)
      visibleActivityLimit = Self.clampedLimit(
        read(.visibleActivityLimit, or: defaults.visibleActivityLimit))
      activityPriorityOrder = Self.normalizedPriorityOrder(
        read(.activityPriorityOrder, or: defaults.activityPriorityOrder))
      commandPaletteShortcut = Self.sanitizedShortcut(
        read(.commandPaletteShortcut, or: defaults.commandPaletteShortcut))
      pluginOverrides = read(.pluginOverrides, or: defaults.pluginOverrides)
      onboardingStatus = read(.onboardingStatus, or: defaults.onboardingStatus)
      // Entry by entry, so one damaged display cannot drop the configuration of the others.
      let storedConfigurations =
        (try? container.decodeIfPresent(
          [String: LossyDisplayConfiguration].self, forKey: .displayConfigurations)) ?? nil
      displayConfigurations = storedConfigurations?.compactMapValues(\.configuration) ?? [:]
    }

    private struct LossyDisplayConfiguration: Decodable {
      let configuration: DisplayConfiguration?

      init(from decoder: any Decoder) throws {
        configuration = try? DisplayConfiguration(from: decoder)
      }
    }

    private static func clampedLimit(_ limit: Int) -> Int {
      min(max(limit, visibleActivityLimits.lowerBound), visibleActivityLimits.upperBound)
    }

    private static func normalizedPriorityOrder(_ order: [PluginID]) -> [PluginID] {
      var seen = Set<PluginID>()
      var result: [PluginID] = []
      result.reserveCapacity(min(order.count, maxActivityPriorityOrderCount))
      for plugin in order {
        let trimmed = plugin.rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { continue }
        let normalized = PluginID(rawValue: trimmed)
        guard seen.insert(normalized).inserted else { continue }
        result.append(normalized)
        if result.count == maxActivityPriorityOrderCount { break }
      }
      return result
    }

    private static func sanitizedShortcut(_ shortcut: GlobalShortcut?) -> GlobalShortcut? {
      guard let shortcut, shortcut.isValid else { return nil }
      return shortcut
    }

    private static func clampedDelay(
      _ value: TimeInterval,
      in range: ClosedRange<TimeInterval>,
      default fallback: TimeInterval
    ) -> TimeInterval {
      guard value.isFinite else { return fallback }
      return min(max(value, range.lowerBound), range.upperBound)
    }
  }

  public nonisolated static let visibleActivityLimits = 1...3
  public nonisolated static let maxActivityPriorityOrderCount = 128
  public nonisolated static let hoverOpenDelayRange: ClosedRange<TimeInterval> = 0.0...1.0
  public nonisolated static let hoverCloseDelayRange: ClosedRange<TimeInterval> = 0.1...1.5
  static let storageKey = "core.settings"

  public var values: Values {
    didSet {
      if values != oldValue {
        persist()
      }
    }
  }

  /// Whether settings were already stored when this object was created. Fixed for its lifetime, so
  /// it tells a user who has run the app before from one who never has.
  public let hadStoredValues: Bool

  /// Whether the onboarding should open by itself: for a user who has never run the app and has
  /// not finished or skipped it. Someone who upgrades from a version without it is not asked.
  public var needsOnboarding: Bool {
    OnboardingPolicy.shouldPresent(
      status: values.onboardingStatus, hadStoredSettings: hadStoredValues)
  }

  @ObservationIgnored private let store: any KeyValueStore

  public init(store: any KeyValueStore) {
    self.store = store
    hadStoredValues = store.data(forKey: Self.storageKey) != nil
    values = store.value(forKey: Self.storageKey) ?? Values()
  }

  public func isEnabled(_ manifest: PluginManifest) -> Bool {
    values.pluginOverrides[manifest.id.rawValue] ?? manifest.isEnabledByDefault
  }

  /// The global settings with the overrides of one display laid over them. A `nil` or unknown
  /// display ID has no overrides, so it gets the global settings.
  public func effective(forDisplay displayID: String?) -> EffectiveDisplaySettings {
    let configuration = displayID.flatMap { values.displayConfigurations[$0] }
    return EffectiveDisplaySettings(
      isNotchShown: configuration?.isNotchShown ?? true,
      theme: configuration?.theme ?? values.theme,
      triggerMode: configuration?.triggerMode ?? values.triggerMode,
      hiddenPlugins: configuration?.hiddenPlugins ?? [])
  }

  /// The stored overrides of one display, or an empty configuration.
  public func configuration(forDisplay displayID: String) -> DisplayConfiguration {
    values.displayConfigurations[displayID] ?? DisplayConfiguration()
  }

  /// Stores the overrides of one display. A configuration that overrides nothing is removed, so a
  /// display that was reset leaves no trace.
  public func setConfiguration(_ configuration: DisplayConfiguration, forDisplay displayID: String)
  {
    if configuration.overridesNothing {
      values.displayConfigurations[displayID] = nil
    } else {
      values.displayConfigurations[displayID] = configuration
    }
  }

  /// Forgets every override of one display, so it uses the global settings again.
  public func resetConfiguration(forDisplay displayID: String) {
    values.displayConfigurations[displayID] = nil
  }

  func setEnabled(_ isEnabled: Bool, for plugin: PluginID) {
    values.pluginOverrides[plugin.rawValue] = isEnabled
  }

  private func persist() {
    do {
      try store.setValue(values, forKey: Self.storageKey)
    } catch {
      assertionFailure("NotchSettings.Values must always be encodable: \(error)")
    }
  }
}
