import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Synchronization
import Testing

@testable import PluginWeather

/// A plugin wired to fakes inside a real host, with a manual clock.
@MainActor
final class WeatherHarness {
  let store: InMemoryStore
  let http: FakeWeatherHTTP
  let locator = FakeLocationProvider()
  let clock = TestClock()
  let opened = WeatherOpenedURLs()
  let fahrenheit = FahrenheitSwitch()
  private(set) var hub: NotchHub
  private(set) var factoryCalls = 0
  static let id = WeatherPlugin.manifest.id

  init(http: FakeWeatherHTTP = FakeWeatherHTTP(), store: InMemoryStore = InMemoryStore()) {
    self.http = http
    self.store = store
    hub = NotchHub(store: store)
  }

  func makePlugin() -> WeatherPlugin {
    factoryCalls += 1
    return WeatherPlugin(
      http: http,
      locator: locator,
      clock: WeatherClock(
        now: { [clock] in clock.now }, sleep: { [clock] in try await clock.sleep($0) }),
      environment: WeatherEnvironment(usesFahrenheit: { [fahrenheit] in fahrenheit.isOn }
      ),
      open: { [opened] in opened.record($0) })
  }

  /// Registers and starts the plugin in the current host.
  @discardableResult
  func start() async throws -> WeatherModel {
    try hub.plugins.register(WeatherPlugin.self) { [self] in makePlugin() }
    hub.plugins.setEnabled(true, for: WeatherPlugin.manifest.id)
    await settle()
    return try model()
  }

  /// A new host on the same preferences, as after a restart.
  @discardableResult
  func restart() async throws -> WeatherModel {
    hub.plugins.shutDown()
    hub = NotchHub(store: store)
    return try await start()
  }

  func model() throws -> WeatherModel {
    let plugin = try #require(hub.plugins.activePlugin(Self.id) as? WeatherPlugin)
    return try #require(plugin.model)
  }

  func disable() {
    hub.plugins.setEnabled(false, for: Self.id)
  }

  func enable() {
    hub.plugins.setEnabled(true, for: Self.id)
  }

  func elapse(_ seconds: TimeInterval) async {
    await clock.advance(by: seconds)
  }

  /// The place the tests use. Coordinates are deliberately more precise than what may be sent.
  static let berlin = GeoPlace(
    id: 2_950_159, name: "Berlin", region: "Berlin", country: "Germany",
    latitude: 52.52437, longitude: 13.41053)
  static let paris = GeoPlace(
    id: 2_988_507, name: "Paris", region: "Île-de-France", country: "France",
    latitude: 48.85341, longitude: 2.3488)

  /// Starts, chooses Berlin and shows the view, so the first fetch has begun.
  func startWithBerlinVisible() async throws -> (WeatherModel, UUID) {
    let model = try await start()
    model.choose(Self.berlin)
    let view = UUID()
    model.viewDidAppear(view)
    await settle()
    return (model, view)
  }

  func temperature(_ model: WeatherModel) -> Double? {
    model.cache?.forecast.current?.temperatureC
  }

  /// One query item of a request URL.
  static func queryValue(_ name: String, in url: URL?) -> String? {
    url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
      .queryItems?.first { $0.name == name }?.value
  }
}

/// What the Mac's region says about temperature, changeable from a test.
final class FahrenheitSwitch: Sendable {
  private let state = Mutex(false)

  var isOn: Bool {
    get { state.withLock { $0 } }
    set { state.withLock { $0 = newValue } }
  }
}
