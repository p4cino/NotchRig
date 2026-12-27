import Foundation
import NotchPluginSDK
import Observation

/// Persistent preferences for `PluginQuickCalc`.
@Observable
@MainActor
final class QuickCalcSettings {
  static let storageKey = "settings"

  struct Values: Equatable, Codable, Sendable {
    /// OFF by default: zero network calls unless user explicitly enables AND clicks Refresh.
    var allowManualCurrencyRefresh = false
    /// Saved currency rates (user-edited or last manual refresh). `nil` uses bundled static rates.
    var customRates: CurrencyRates?
    /// Sets `sharingType = .none` on the quick-input pop-out panel.
    var hideInputFromScreenCapture = true

    init() {}

    init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      allowManualCurrencyRefresh =
        (try? container.decodeIfPresent(Bool.self, forKey: .allowManualCurrencyRefresh)) ?? false
      if let decodedRates = try? container.decodeIfPresent(CurrencyRates.self, forKey: .customRates)
      {
        do {
          try decodedRates.validateAll()
          customRates = decodedRates
        } catch {
          customRates = nil
        }
      } else {
        customRates = nil
      }
      hideInputFromScreenCapture =
        (try? container.decodeIfPresent(Bool.self, forKey: .hideInputFromScreenCapture)) ?? true
    }
  }

  var values: Values {
    didSet {
      guard values != oldValue else { return }
      save()
      onChange?(values, oldValue)
    }
  }

  var activeRates: CurrencyRates {
    values.customRates ?? .bundledReference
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
      // Stale write after plugin disable.
    } catch {
      assertionFailure("QuickCalcSettings.Values must always be encodable: \(error)")
    }
  }
}
