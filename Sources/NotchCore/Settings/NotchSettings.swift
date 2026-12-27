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
    public var commandPaletteShortcut: GlobalShortcut? {
      didSet {
        commandPaletteShortcut = Self.sanitizedShortcut(commandPaletteShortcut)
      }
    }
    /// Explicit user choices only, so changing a plugin's default still reaches users who never
    /// touched its toggle.
    var pluginOverrides: [String: Bool] = [:]

    public init() {}

    /// Tolerates missing and unknown values, so settings survive upgrades and downgrades.
    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      let defaults = Self()
      func read<Value: Decodable>(_ key: CodingKeys, or fallback: Value) -> Value {
        (try? container.decodeIfPresent(Value.self, forKey: key)) ?? fallback
      }
      theme = read(.theme, or: defaults.theme)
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
      commandPaletteShortcut = Self.sanitizedShortcut(
        read(.commandPaletteShortcut, or: defaults.commandPaletteShortcut))
      pluginOverrides = read(.pluginOverrides, or: defaults.pluginOverrides)
    }

    private static func clampedLimit(_ limit: Int) -> Int {
      min(max(limit, visibleActivityLimits.lowerBound), visibleActivityLimits.upperBound)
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

  @ObservationIgnored private let store: any KeyValueStore

  public init(store: any KeyValueStore) {
    self.store = store
    values = store.value(forKey: Self.storageKey) ?? Values()
  }

  public func isEnabled(_ manifest: PluginManifest) -> Bool {
    values.pluginOverrides[manifest.id.rawValue] ?? manifest.isEnabledByDefault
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
