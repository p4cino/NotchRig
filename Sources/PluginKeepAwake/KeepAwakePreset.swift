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
    case .fifteenMinutes: "15m"
    case .thirtyMinutes: "30m"
    case .oneHour: "1h"
    case .indefinite: "Indefinite"
    }
  }

  var title: String {
    switch self {
    case .fifteenMinutes: "15 Minutes"
    case .thirtyMinutes: "30 Minutes"
    case .oneHour: "1 Hour"
    case .indefinite: "Indefinite"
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
    case .preventDisplaySleep: "Display & System"
    case .preventSystemSleep: "System Only"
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
