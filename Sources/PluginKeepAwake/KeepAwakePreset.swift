import Foundation

/// Built-in durations offered for a Keep Awake session.
enum KeepAwakePreset: String, CaseIterable, Hashable, Codable, Sendable, Identifiable {
  case fifteenMinutes
  case thirtyMinutes
  case oneHour
  case indefinite

  var id: Self { self }

  /// Session length in seconds, or `nil` for an indefinite session.
  var duration: TimeInterval? {
    switch self {
    case .fifteenMinutes: 900
    case .thirtyMinutes: 1800
    case .oneHour: 3600
    case .indefinite: nil
    }
  }

  var shortLabel: String {
    switch self {
    case .fifteenMinutes: L10n.string("15m")
    case .thirtyMinutes: L10n.string("30m")
    case .oneHour: L10n.string("1h")
    case .indefinite: L10n.string("Indefinite")
    }
  }

  /// The Command Palette key that starts a session with this preset. The switch is exhaustive, so
  /// a new preset cannot ship without a key.
  var startCommandKey: String {
    switch self {
    case .fifteenMinutes: KeepAwakePlugin.CommandKey.start15Minutes
    case .thirtyMinutes: KeepAwakePlugin.CommandKey.start30Minutes
    case .oneHour: KeepAwakePlugin.CommandKey.start1Hour
    case .indefinite: KeepAwakePlugin.CommandKey.startIndefinitely
    }
  }

  var title: String {
    switch self {
    case .fifteenMinutes: L10n.string("15 Minutes")
    case .thirtyMinutes: L10n.string("30 Minutes")
    case .oneHour: L10n.string("1 Hour")
    case .indefinite: L10n.string("Indefinite")
    }
  }
}

/// Which kind of idle sleep is prevented while Keep Awake is active.
enum KeepAwakeMode: String, CaseIterable, Hashable, Codable, Sendable, Identifiable {
  case preventDisplaySleep
  case preventSystemSleep

  var id: Self { self }

  var title: String {
    switch self {
    case .preventDisplaySleep: L10n.string("Display & System")
    case .preventSystemSleep: L10n.string("System Only")
    }
  }
}

/// Persisted user preferences for the Keep Awake plugin.
struct KeepAwakePreferences: Hashable, Codable, Sendable {
  var defaultPreset: KeepAwakePreset
  var mode: KeepAwakeMode

  init(defaultPreset: KeepAwakePreset = .oneHour, mode: KeepAwakeMode = .preventDisplaySleep) {
    self.defaultPreset = defaultPreset
    self.mode = mode
  }

  /// Falls back per field when a stored value is unrecognized or damaged.
  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = Self()
    let rawPreset = try? container.decodeIfPresent(String.self, forKey: .defaultPreset)
    defaultPreset = rawPreset.flatMap(KeepAwakePreset.init(rawValue:)) ?? defaults.defaultPreset
    let rawMode = try? container.decodeIfPresent(String.self, forKey: .mode)
    mode = rawMode.flatMap(KeepAwakeMode.init(rawValue:)) ?? defaults.mode
  }
}
