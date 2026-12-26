import Foundation
import NotchPluginSDK
import Observation

/// Look of the expanded notch and of the pill on displays without a notch.
public enum NotchTheme: String, CaseIterable, Codable, Sendable {
  case liquidGlass
  case classicBlack
}

/// User preferences owned by the core. Every change is persisted immediately.
@Observable
@MainActor
public final class NotchSettings {
  public struct Values: Equatable, Codable, Sendable {
    public var theme = NotchTheme.liquidGlass
    public var displayPolicy = DisplayPolicy.followActiveDisplay
    public var isHiddenFromScreenCapture = false
    public var visibleActivityLimit = 2 {
      didSet { visibleActivityLimit = Self.clampedLimit(visibleActivityLimit) }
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
      isHiddenFromScreenCapture = read(
        .isHiddenFromScreenCapture, or: defaults.isHiddenFromScreenCapture)
      visibleActivityLimit = Self.clampedLimit(
        read(.visibleActivityLimit, or: defaults.visibleActivityLimit))
      pluginOverrides = read(.pluginOverrides, or: defaults.pluginOverrides)
    }

    private static func clampedLimit(_ limit: Int) -> Int {
      min(max(limit, visibleActivityLimits.lowerBound), visibleActivityLimits.upperBound)
    }
  }

  public nonisolated static let visibleActivityLimits = 1...3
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
