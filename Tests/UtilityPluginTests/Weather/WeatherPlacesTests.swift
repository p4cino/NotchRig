import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginWeather

@MainActor
struct WeatherPlacesTests {
  private let harness: WeatherHarness
  private var http: FakeWeatherHTTP { harness.http }
  private var locator: FakeLocationProvider { harness.locator }

  init(
    http: FakeWeatherHTTP = FakeWeatherHTTP(fallback: .response(.ok(WeatherFixtures.berlinSearch)))
  ) {
    harness = WeatherHarness(http: http)
  }

  // MARK: City search

  @Test func aSearchMakesOneRequestAndListsTheResultsToPickFrom() async throws {
    let model = try await harness.start()

    model.searchCities("Berlin")
    #expect(model.search == .searching)
    await settle()

    guard case .results(let places) = model.search else {
      Issue.record("Expected results")
      return
    }
    #expect(places.map(\.id) == [2_950_159, 5_083_330, 9])
    #expect(http.requestCount == 1)
    let url = try #require(http.requests.first?.url)
    #expect(url.host == "geocoding-api.open-meteo.com")
    #expect(
      URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first {
        $0.name == "name"
      }?.value == "Berlin")
    // Choosing is not a request: the list stays a list until a result is picked.
    #expect(model.place == nil)
  }

  @Test func shortTextMakesNoRequest() async throws {
    let model = try await harness.start()

    model.searchCities("")
    model.searchCities("b")
    model.searchCities("   ")
    await settle()

    #expect(http.requestCount == 0)
    #expect(model.search == .idle)
  }

  @Test func noMatchAndFailureAreStatesOfTheirOwn() async throws {
    let model = try await harness.start()
    http.enqueue(
      .response(.ok(WeatherFixtures.noResults)), .failure(URLError(.notConnectedToInternet)))

    model.searchCities("Nowhereville")
    await settle()
    #expect(model.search == .empty)

    model.searchCities("Nowhereville")
    await settle()
    #expect(model.search == .failed(.offline))
  }

  @Test func aNewSearchReplacesTheOldOneAndTheOldAnswerIsDropped() async throws {
    let model = try await harness.start()
    http.enqueue(.hold)

    model.searchCities("Berlin")
    await settle()
    #expect(http.heldCount == 1)
    model.searchCities("Paris")
    await settle()
    guard case .results = model.search else {
      Issue.record("Expected the second search's results")
      return
    }

    http.release(.success(.ok(WeatherFixtures.noResults)))
    await settle()

    guard case .results = model.search else {
      Issue.record("The first search's answer must not replace the second's")
      return
    }
  }

  @Test func clearingTheSearchDropsALateAnswer() async throws {
    let model = try await harness.start()
    http.enqueue(.hold)
    model.searchCities("Berlin")
    await settle()

    model.clearSearch()
    http.release(.success(.ok(WeatherFixtures.berlinSearch)))
    await settle()

    #expect(model.search == .idle)
  }

  @Test func stoppingDuringASearchDropsTheAnswer() async throws {
    let model = try await harness.start()
    http.enqueue(.hold)
    model.searchCities("Berlin")
    await settle()

    harness.disable()
    http.release(.success(.ok(WeatherFixtures.berlinSearch)))
    await settle()

    #expect(model.search == .idle)
  }

  // MARK: Manual city

  @Test func pickingAResultStoresTheCityWithRoundedCoordinates() async throws {
    let model = try await harness.start()
    model.searchCities("Berlin")
    await settle()
    guard case .results(let places) = model.search else {
      Issue.record("Expected results")
      return
    }

    model.choose(places[0])

    let place = try #require(model.place)
    #expect(place.id == "city:2950159")
    #expect(place.name == "Berlin")
    #expect(place.detail == "Berlin, Germany")
    #expect(place.kind == .city)
    #expect(place.coordinate.latitude == 52.52)
    #expect(place.coordinate.longitude == 13.41)
    #expect(model.search == .idle)
  }

  @Test func theChosenCitySurvivesARestartAndAsksNobody() async throws {
    let model = try await harness.start()
    model.choose(WeatherHarness.berlin)

    let restarted = try await harness.restart()

    #expect(restarted.place?.name == "Berlin")
    #expect(restarted.place?.coordinate.latitude == 52.52)
    #expect(http.requestCount == 0)
    #expect(restarted.display == .loading)
  }

  @Test func choosingAnotherCityDropsTheOldForecastAndFailures() async throws {
    http.enqueue(.response(.status(500)))
    let model = try await harness.start()
    model.choose(WeatherHarness.berlin)
    model.viewDidAppear(UUID())
    await settle()
    #expect(model.failure == .server(status: 500))

    // Berlin's reply (the search fixture) is not a forecast either, which is a failure too.
    model.choose(WeatherHarness.paris)
    #expect(model.failure == nil)
    #expect(model.cache == nil)
    #expect(model.refresh == RefreshState())
  }

  @Test func choosingACityWhileHiddenMakesNoRequestUntilTheViewAppears() async throws {
    let http = FakeWeatherHTTP()
    let harness = WeatherHarness(http: http)
    let model = try await harness.start()

    model.choose(WeatherHarness.berlin)
    await settle()
    await harness.elapse(3600)
    #expect(http.requestCount == 0)
    #expect(model.display == .loading)

    model.viewDidAppear(UUID())
    await settle()
    #expect(http.requestCount == 1)
  }

  @Test func choosingACityWhileVisibleFetchesItAtOnce() async throws {
    let http = FakeWeatherHTTP()
    let harness = WeatherHarness(http: http)
    let (model, _) = try await harness.startWithBerlinVisible()

    model.choose(WeatherHarness.paris)
    await settle()

    #expect(http.requestCount == 2)
    let url = http.requests.last?.url
    #expect(WeatherHarness.queryValue("latitude", in: url) == "48.85")
    #expect(WeatherHarness.queryValue("longitude", in: url) == "2.35")
  }

  @Test func forgettingThePlaceRemovesItsDataAndStopsRefreshing() async throws {
    let http = FakeWeatherHTTP()
    let harness = WeatherHarness(http: http)
    let (model, _) = try await harness.startWithBerlinVisible()

    model.forgetPlace()
    await settle()

    #expect(model.place == nil)
    #expect(model.cache == nil)
    #expect(model.display == .needsPlace)
    #expect(!model.isLoopRunning)
    let restarted = try await harness.restart()
    #expect(restarted.place == nil)
    #expect(restarted.cache == nil)
  }

  // MARK: Current location

  @Test func nothingAsksForLocationUntilTheButtonIsPressed() async throws {
    let model = try await harness.start()
    model.viewDidAppear(UUID())
    await settle()
    await harness.elapse(7200)

    #expect(locator.authorizationRequests == 0)
    #expect(locator.fixRequests == 0)
    #expect(model.locationStatus == .idle)
  }

  @Test func theButtonAsksOnceTakesOneFixAndKeepsARoundedPlace() async throws {
    let model = try await harness.start()

    model.useMyLocation()
    #expect(model.locationStatus == .locating)
    await settle()

    #expect(locator.authorizationRequests == 1)
    #expect(locator.fixRequests == 1)
    let place = try #require(model.place)
    #expect(place.kind == .located)
    #expect(place.id == "geo:52.52,13.4")
    #expect(place.coordinate.latitude == 52.52)
    #expect(place.coordinate.longitude == 13.4)
    #expect(model.locationStatus == .idle)
    #expect(harness.http.requestCount == 0)
  }

  @Test func theLocatedPlaceIsFetchedWithRoundedCoordinatesWhenVisible() async throws {
    let http = FakeWeatherHTTP()
    let harness = WeatherHarness(http: http)
    let model = try await harness.start()
    model.viewDidAppear(UUID())
    harness.locator.fix = .success(LocationFix(latitude: 50.061389, longitude: 19.937222))

    model.useMyLocation()
    await settle()

    let url = try #require(http.requests.first?.url)
    let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
    #expect(query.first { $0.name == "latitude" }?.value == "50.06")
    #expect(query.first { $0.name == "longitude" }?.value == "19.94")
    #expect(!url.absoluteString.contains("50.061"))
  }

  @Test func aRefusedPromptShowsDeniedAndTakesNoFix() async throws {
    locator.authorization = .denied
    let model = try await harness.start()

    model.useMyLocation()
    await settle()

    #expect(model.locationStatus == .denied)
    #expect(locator.fixRequests == 0)
    #expect(model.place == nil)

    model.openLocationSettings()
    #expect(harness.opened.urls.count == 1)
    #expect(harness.opened.urls.first?.absoluteString.contains("Privacy_LocationServices") == true)
  }

  @Test func aDeniedAnswerCanBeTriedAgainAfterTheUserChangedTheirMind() async throws {
    locator.authorization = .denied
    let model = try await harness.start()
    model.useMyLocation()
    await settle()
    #expect(model.locationStatus == .denied)

    locator.authorization = .authorized
    model.useMyLocation()
    await settle()

    #expect(model.locationStatus == .idle)
    #expect(model.place?.kind == .located)
  }

  @Test func aRestrictedMacIsSaidSo() async throws {
    locator.authorization = .restricted
    let model = try await harness.start()

    model.useMyLocation()
    await settle()

    #expect(model.locationStatus == .restricted)
    #expect(locator.fixRequests == 0)
  }

  @Test func aFailedFixIsReportedAndKeepsTheOldPlace() async throws {
    let model = try await harness.start()
    model.choose(WeatherHarness.berlin)
    locator.fix = .failure(LocationError.timedOut)

    model.useMyLocation()
    await settle()

    #expect(model.locationStatus == .failed)
    #expect(model.place?.name == "Berlin")

    locator.fix = .failure(LocationError.denied)
    model.useMyLocation()
    await settle()
    #expect(model.locationStatus == .denied)
  }

  @Test func aNonsenseFixIsRefused() async throws {
    locator.fix = .success(LocationFix(latitude: .nan, longitude: 500))
    let model = try await harness.start()

    model.useMyLocation()
    await settle()

    #expect(model.locationStatus == .failed)
    #expect(model.place == nil)
  }

  @Test func pressingTwiceWhileWaitingAsksOnce() async throws {
    locator.holdsPrompt = true
    let model = try await harness.start()

    model.useMyLocation()
    model.useMyLocation()
    await settle()
    #expect(locator.authorizationRequests == 1)

    locator.answerPrompt()
    await settle()
    #expect(locator.fixRequests == 1)
    #expect(model.place?.kind == .located)
  }

  @Test func cancellingWhileThePromptIsOpenReleasesTheLocatorAndSavesNothing() async throws {
    locator.holdsPrompt = true
    let model = try await harness.start()
    model.useMyLocation()
    await settle()

    model.cancelLocating()
    await settle()

    #expect(locator.cancelCount == 1)
    #expect(model.locationStatus == .idle)
    locator.answerPrompt()
    await settle()
    #expect(model.place == nil)
    #expect(locator.fixRequests == 0)
  }

  @Test func disablingWhileThePromptIsOpenCancelsItAndDiscardsTheGrant() async throws {
    locator.holdsPrompt = true
    locator.ignoresCancel = true
    let model = try await harness.start()
    model.useMyLocation()
    await settle()

    harness.disable()
    await settle()
    #expect(locator.cancelCount >= 1)
    // A provider that answers anyway changes nothing.
    locator.answerPrompt()
    await settle()

    #expect(model.place == nil)
    #expect(locator.fixRequests == 0)
  }

  @Test func aFixThatArrivesAfterStopIsDropped() async throws {
    locator.holdsFix = true
    locator.ignoresCancel = true
    let model = try await harness.start()
    model.useMyLocation()
    await settle()
    #expect(locator.fixRequests == 1)

    harness.disable()
    await settle()
    locator.deliverFix()
    await settle()

    #expect(model.place == nil)
    harness.enable()
    await settle()
    #expect(try harness.model().place == nil)
  }

  @Test func choosingACityWhileLocatingCancelsTheLocation() async throws {
    locator.holdsFix = true
    let model = try await harness.start()
    model.useMyLocation()
    await settle()

    model.choose(WeatherHarness.paris)
    await settle()

    #expect(model.place?.name == "Paris")
    #expect(locator.cancelCount == 1)
    #expect(model.locationStatus == .idle)
  }
}

@MainActor
struct WeatherPluginTests {
  @Test func manifestMatchesWhatThePluginDoes() {
    let manifest = WeatherPlugin.manifest

    #expect(manifest.id == PluginID("dev.notchrig.weather"))
    #expect(!manifest.isEnabledByDefault)
    #expect(manifest.tabGroup == nil)
    #expect(manifest.permissions == [.location])
    #expect(manifest.category == .productivity)
  }

  @Test func startingPromptsForNothing() async throws {
    let harness = WeatherHarness()
    _ = try await harness.start()
    await settle()

    #expect(harness.http.requestCount == 0)
    #expect(harness.locator.authorizationRequests == 0)
    #expect(harness.locator.cancelCount == 0)
    #expect(harness.clock.sleeperCount == 0)
  }

  @Test func theLocatorIsReleasedWhenThePluginStops() async throws {
    let harness = WeatherHarness()
    _ = try await harness.start()

    harness.disable()

    #expect(harness.locator.cancelCount == 1)
    #expect(harness.hub.plugins.activePlugin(WeatherHarness.id) == nil)
  }

  @Test func switchingThePluginBackOnStartsFromTheStoredPlace() async throws {
    let harness = WeatherHarness()
    let model = try await harness.start()
    model.choose(WeatherHarness.berlin)

    harness.disable()
    harness.enable()
    await settle()

    #expect(try harness.model().place?.name == "Berlin")
    #expect(harness.http.requestCount == 0)
  }
}
