import Foundation
import NotchPluginSDK

#if os(macOS)
  import AppKit
  import SwiftUI
#endif

/// Current temperature, a condition icon and a short forecast for a city the user chose, from
/// Open-Meteo, which needs no key or account.
///
/// The request carries two rounded coordinates and nothing that identifies the user or the Mac.
/// The plugin asks for the forecast only while its view is on screen and the data is older than
/// 30 minutes. Location is optional and is requested only after the user presses *Use my location*.
public final class WeatherPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchrig.weather"),
    name: L10n.string("Weather"),
    shortName: L10n.string("Weather"),
    summary: L10n.string(
      "Temperature, conditions and a short forecast for your city, with no account."),
    category: .productivity,
    systemImage: "cloud.sun",
    isEnabledByDefault: false,
    permissions: [.location]
  )

  private(set) var model: WeatherModel?
  private let http: any WeatherHTTPClient
  private let locator: any LocationProvider
  private let clock: WeatherClock
  private let environment: WeatherEnvironment
  private let open: @MainActor @Sendable (URL) -> Void

  #if os(macOS)
    public convenience init() {
      self.init(
        http: URLSessionWeatherHTTPClient(),
        locator: CoreLocationProvider(),
        clock: .system(tolerance: { _ in .seconds(5) }),
        environment: .system,
        open: { NSWorkspace.shared.open($0) }
      )
    }
  #endif

  /// Creating the plugin touches nothing: no request, no location manager, no task.
  init(
    http: any WeatherHTTPClient,
    locator: any LocationProvider,
    clock: WeatherClock,
    environment: WeatherEnvironment,
    open: @escaping @MainActor @Sendable (URL) -> Void
  ) {
    self.http = http
    self.locator = locator
    self.clock = clock
    self.environment = environment
    self.open = open
  }

  /// Reads the stored city and forecast. No request, no prompt, no task.
  public func start(context: PluginContext) {
    model?.stop()
    model = WeatherModel(
      context: context, http: http, locator: locator, clock: clock, environment: environment,
      open: open)
  }

  public func stop() {
    model?.stop()
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(WeatherView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(WeatherSettingsView(model: $0)) }
    }
  #endif
}
