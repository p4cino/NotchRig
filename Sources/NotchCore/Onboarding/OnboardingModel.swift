import Foundation
import NotchPluginSDK

/// How the first-run onboarding ended. Stored in the core settings, so it shows once.
public enum OnboardingStatus: String, Codable, Sendable {
  /// The user chose plugins and pressed Done.
  case completed
  /// The user skipped it, or closed its window, and kept the defaults.
  case skipped
}

/// The kind of plugin a section of the onboarding lists. They follow the groups in which
/// `BuiltInPlugins` registers the plugins, which is also the order of their tabs.
public enum OnboardingGroup: String, CaseIterable, Identifiable, Sendable {
  case everyday
  case media
  case developer
  case system

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .everyday: NotchStrings.string("Everyday")
    case .media: NotchStrings.string("Media")
    case .developer: NotchStrings.string("Developer")
    case .system: NotchStrings.string("System")
    }
  }

  /// The group of a plugin the app did not assign one to, from its manifest category.
  public static func fallback(for category: PluginCategory) -> OnboardingGroup {
    switch category {
    case .communication, .productivity: .everyday
    case .media: .media
    case .developer: .developer
    case .system: .system
    }
  }
}

/// Ready-made answers to "which plugins do I want?". All of them are computed from the manifests,
/// so a new plugin falls under the right preset without editing this file.
public enum OnboardingPreset: String, CaseIterable, Identifiable, Sendable {
  /// What the app enables today for a user who changes nothing.
  case defaults
  /// The default plugins that at most ask for a gentle permission.
  case essentials
  /// The default plugins that can never ask for a permission.
  case minimal
  /// Every built-in plugin, including those that are off by default.
  case everything

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .defaults: NotchStrings.string("Default")
    case .essentials: NotchStrings.string("Essentials")
    case .minimal: NotchStrings.string("Minimal")
    case .everything: NotchStrings.string("Everything")
    }
  }

  public var summary: String {
    switch self {
    case .defaults:
      NotchStrings.string("The plugins that are on in a fresh install.")
    case .essentials:
      NotchStrings.string(
        "Default plugins that can at most ask for Calendars, Reminders, Notifications, "
          + "Bluetooth, Location, Downloads or Keychain.")
    case .minimal:
      NotchStrings.string("Default plugins that never ask for any permission.")
    case .everything:
      NotchStrings.string("Every plugin, including the ones that are off by default.")
    }
  }

  /// Permissions that Essentials accepts. The rest (accessibility, screen and audio capture,
  /// camera, microphone, speech, automation and the local network) are the ones a user is most
  /// surprised to be asked for.
  static let gentlePermissions: Set<PluginPermission> = [
    .calendars, .reminders, .notifications, .bluetooth, .location, .downloadsFolder, .keychain,
  ]

  /// The plugins among `manifests` that this preset turns on.
  public func enabledPlugins(among manifests: [PluginManifest]) -> Set<PluginID> {
    let chosen =
      switch self {
      case .defaults: manifests.filter(\.isEnabledByDefault)
      case .essentials:
        manifests.filter {
          $0.isEnabledByDefault && $0.permissions.isSubset(of: Self.gentlePermissions)
        }
      case .minimal: manifests.filter { $0.isEnabledByDefault && $0.permissions.isEmpty }
      case .everything: manifests
      }
    return Set(chosen.map(\.id))
  }
}

/// One plugin as the onboarding lists it.
public struct OnboardingPluginRow: Identifiable, Equatable, Sendable {
  public let manifest: PluginManifest

  public var id: PluginID { manifest.id }

  /// What the plugin may ask for later, in a stable order. Nothing is asked now.
  public var permissions: [PluginPermission] {
    manifest.permissions.sorted { $0.rawValue < $1.rawValue }
  }
}

/// A group of plugins in the onboarding.
public struct OnboardingSection: Identifiable, Equatable, Sendable {
  public let group: OnboardingGroup
  public let rows: [OnboardingPluginRow]

  public var id: OnboardingGroup { group }
}

/// The plugins of the onboarding, grouped like `BuiltInPlugins` and in tab order.
public struct OnboardingCatalog: Equatable, Sendable {
  public let sections: [OnboardingSection]

  /// `groups` says in which group the app registered each plugin. A plugin missing from it is
  /// grouped by its manifest category. Empty groups are left out, and rows keep the order of
  /// `manifests`.
  public init(manifests: [PluginManifest], groups: [PluginID: OnboardingGroup]) {
    var rows: [OnboardingGroup: [OnboardingPluginRow]] = [:]
    for manifest in manifests {
      let group = groups[manifest.id] ?? .fallback(for: manifest.category)
      rows[group, default: []].append(OnboardingPluginRow(manifest: manifest))
    }
    sections = OnboardingGroup.allCases.compactMap { group in
      rows[group].map { OnboardingSection(group: group, rows: $0) }
    }
  }

  public var manifests: [PluginManifest] {
    sections.flatMap(\.rows).map(\.manifest)
  }
}

/// The plugins the user has switched on in the onboarding so far. A plain value: nothing is applied
/// until `OnboardingController.finish()`.
public struct OnboardingSelection: Equatable, Sendable {
  public private(set) var enabled: Set<PluginID>

  public init(enabled: Set<PluginID>) {
    self.enabled = enabled
  }

  public func isEnabled(_ plugin: PluginID) -> Bool {
    enabled.contains(plugin)
  }

  public mutating func setEnabled(_ isEnabled: Bool, for plugin: PluginID) {
    if isEnabled {
      enabled.insert(plugin)
    } else {
      enabled.remove(plugin)
    }
  }

  public mutating func apply(_ preset: OnboardingPreset, among manifests: [PluginManifest]) {
    enabled = preset.enabledPlugins(among: manifests)
  }

  /// The first preset that the selection equals, or `nil` for a custom mix.
  public func matchingPreset(among manifests: [PluginManifest]) -> OnboardingPreset? {
    OnboardingPreset.allCases.first { $0.enabledPlugins(among: manifests) == enabled }
  }
}

/// Decides whether the onboarding opens by itself.
public enum OnboardingPolicy {
  /// It opens once, for a user who has never used the app: no recorded outcome and no settings
  /// stored before this launch. Someone who upgrades already has settings, so is never put through
  /// it, but can open it from Settings.
  public static func shouldPresent(status: OnboardingStatus?, hadStoredSettings: Bool) -> Bool {
    status == nil && !hadStoredSettings
  }
}
