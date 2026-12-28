import Foundation
import NotchPluginSDK
import Observation

/// Persistent preferences for `PluginLauncher`.
@Observable
@MainActor
final class LauncherSettings {
  static let storageKey = "settings"

  struct Values: Equatable, Codable, Sendable {
    /// Opt-in global shortcut (`⌥⇧L`). Default OFF so nothing is registered at `start()`.
    var isGlobalShortcutEnabled = false
    /// Sets `sharingType = .none` on the floating launcher panel.
    var hidePanelFromScreenCapture = true

    init() {}

    init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      isGlobalShortcutEnabled =
        (try? container.decodeIfPresent(Bool.self, forKey: .isGlobalShortcutEnabled)) ?? false
      hidePanelFromScreenCapture =
        (try? container.decodeIfPresent(Bool.self, forKey: .hidePanelFromScreenCapture)) ?? true
    }
  }

  var values: Values {
    didSet {
      guard values != oldValue else { return }
      save()
      onChange?(values, oldValue)
    }
  }

  @ObservationIgnored var onChange: (@MainActor (Values, Values) -> Void)?
  @ObservationIgnored private let context: PluginContext

  init(context: PluginContext) {
    self.context = context
    values = context.preference(Values.self, forKey: Self.storageKey) ?? Values()
  }

  private func save() {
    do {
      try context.setPreference(values, forKey: Self.storageKey)
    } catch PluginContextError.inactive {
      // A settings view can briefly outlive plugin disable.
    } catch {
      assertionFailure("LauncherSettings.Values must always be encodable: \(error)")
    }
  }
}
