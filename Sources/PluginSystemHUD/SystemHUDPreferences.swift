import Foundation

/// Persisted user preferences for the System HUD plugin.
public struct SystemHUDPreferences: Hashable, Codable, Sendable {
  public static let autoHideRange: ClosedRange<Double> = 0.5...10.0
  public static let defaultAutoHideSeconds: Double = 2.0

  public var showVolumeHUD: Bool
  public var showBrightnessHUD: Bool
  public var showKeyboardBacklightHUD: Bool
  public var autoHideSeconds: Double {
    didSet { autoHideSeconds = Self.normalizeAutoHide(autoHideSeconds) }
  }

  public init(
    showVolumeHUD: Bool = true,
    showBrightnessHUD: Bool = true,
    showKeyboardBacklightHUD: Bool = true,
    autoHideSeconds: Double = defaultAutoHideSeconds
  ) {
    self.showVolumeHUD = showVolumeHUD
    self.showBrightnessHUD = showBrightnessHUD
    self.showKeyboardBacklightHUD = showKeyboardBacklightHUD
    self.autoHideSeconds = Self.normalizeAutoHide(autoHideSeconds)
  }

  /// Tolerates missing, unknown, and out-of-range fields from persisted preferences.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = Self()
    showVolumeHUD =
      (try? container.decodeIfPresent(Bool.self, forKey: .showVolumeHUD))
      ?? defaults.showVolumeHUD
    showBrightnessHUD =
      (try? container.decodeIfPresent(Bool.self, forKey: .showBrightnessHUD))
      ?? defaults.showBrightnessHUD
    showKeyboardBacklightHUD =
      (try? container.decodeIfPresent(Bool.self, forKey: .showKeyboardBacklightHUD))
      ?? defaults.showKeyboardBacklightHUD
    let rawAutoHide =
      (try? container.decodeIfPresent(Double.self, forKey: .autoHideSeconds))
      ?? defaults.autoHideSeconds
    autoHideSeconds = Self.normalizeAutoHide(rawAutoHide)
  }

  public func isHUDEnabled(for channel: SystemHUDChannel) -> Bool {
    switch channel {
    case .volume: showVolumeHUD
    case .displayBrightness: showBrightnessHUD
    case .keyboardBacklight: showKeyboardBacklightHUD
    }
  }

  private static func normalizeAutoHide(_ value: Double) -> Double {
    guard value.isFinite else { return defaultAutoHideSeconds }
    return min(max(value, autoHideRange.lowerBound), autoHideRange.upperBound)
  }
}
