import Foundation
import NotchPluginSDK
import Observation

/// The one preference of the plugin: which browser "save the current tab" reads.
@Observable
@MainActor
final class BookmarksSettings {
  struct Values: Equatable, Codable, Sendable {
    var browser = BrowserPreference.automatic

    init() {}

    /// Falls back field by field, so a damaged or newer preference keeps working.
    init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      browser =
        (try? container.decodeIfPresent(BrowserPreference.self, forKey: .browser)) ?? .automatic
    }
  }

  static let storageKey = "settings"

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
      // A settings view can outlive the plugin by one update; its write is stale.
    } catch {
      assertionFailure("BookmarksSettings.Values must always be encodable: \(error)")
    }
  }
}
