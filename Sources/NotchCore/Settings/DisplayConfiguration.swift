import Foundation

/// What the user changed for one particular display. Every field is optional: `nil` means "use the
/// global setting", so a display without a stored configuration behaves exactly as before.
///
/// Stored by `DisplayMetrics.stableID` (the persistent display UUID), so a configuration survives
/// unplugging, reconnecting and re-ordering displays.
public struct DisplayConfiguration: Equatable, Codable, Sendable {
  /// `false` hides the notch or pill on this display. `nil` follows the global behavior (shown).
  public var isNotchShown: Bool?
  /// Look of the expanded notch and of the pill on this display.
  public var theme: NotchTheme?
  /// How the notch opens on this display.
  public var triggerMode: NotchTriggerMode?
  /// Plugins that do not appear on this display. Plugins not listed here appear as usual.
  public var hiddenPlugins: Set<String>
  /// Last known display name, so Settings can still label a display that is not connected.
  public var lastKnownName: String?

  public init(
    isNotchShown: Bool? = nil,
    theme: NotchTheme? = nil,
    triggerMode: NotchTriggerMode? = nil,
    hiddenPlugins: Set<String> = [],
    lastKnownName: String? = nil
  ) {
    self.isNotchShown = isNotchShown
    self.theme = theme
    self.triggerMode = triggerMode
    self.hiddenPlugins = hiddenPlugins
    self.lastKnownName = lastKnownName
  }

  /// `true` when nothing differs from the global configuration.
  public var overridesNothing: Bool {
    isNotchShown == nil && theme == nil && triggerMode == nil && hiddenPlugins.isEmpty
  }

  /// Tolerates missing and unknown values, so settings survive upgrades and downgrades.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    isNotchShown = (try? container.decodeIfPresent(Bool.self, forKey: .isNotchShown)) ?? nil
    theme = (try? container.decodeIfPresent(NotchTheme.self, forKey: .theme)) ?? nil
    triggerMode =
      (try? container.decodeIfPresent(NotchTriggerMode.self, forKey: .triggerMode)) ?? nil
    hiddenPlugins =
      (try? container.decodeIfPresent(Set<String>.self, forKey: .hiddenPlugins)) ?? []
    lastKnownName = (try? container.decodeIfPresent(String.self, forKey: .lastKnownName)) ?? nil
  }
}

/// The settings that apply to one display after its overrides are laid over the global ones.
public struct EffectiveDisplaySettings: Equatable, Sendable {
  public var isNotchShown: Bool
  public var theme: NotchTheme
  public var triggerMode: NotchTriggerMode
  public var hiddenPlugins: Set<String>

  public init(
    isNotchShown: Bool = true,
    theme: NotchTheme = .liquidGlass,
    triggerMode: NotchTriggerMode = .hoverAndClick,
    hiddenPlugins: Set<String> = []
  ) {
    self.isNotchShown = isNotchShown
    self.theme = theme
    self.triggerMode = triggerMode
    self.hiddenPlugins = hiddenPlugins
  }
}
