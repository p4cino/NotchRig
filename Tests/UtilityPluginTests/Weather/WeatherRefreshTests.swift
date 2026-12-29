import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginWeather

@MainActor
struct WeatherRefreshTests {
  private let harness: WeatherHarness
  private var http: FakeWeatherHTTP { harness.http }

  init(http: FakeWeatherHTTP = FakeWeatherHTTP()) {
    harness = WeatherHarness(http: http)
  }

  // MARK: Nothing runs unasked

  @Test func startingTheNotchMakesNoRequestAndAsksForNoLocation() async throws {
    let model = try await harness.start()
    model.choose(WeatherHarness.berlin)
    _ = try await harness.restart()

    #expect(http.requestCount == 0)
    #expect(harness.locator.authorizationRequests == 0)
    #expect(harness.locator.fixRequests == 0)
    #expect(try harness.model().isLoopRunning == false)
    #expect(harness.clock.sleeperCount == 0)
  }

  @Test func aDisabledPluginIsNeverCreatedAndTouchesNothing() async throws {
    let model = try await harness.start()
    model.choose(WeatherHarness.berlin)
    harness.disable()
    await settle()
    let created = harness.factoryCalls

    // A new launch with the plugin switched off.
    let restarted = WeatherHarness(http: http, store: harness.store)
    try restarted.hub.plugins.register(WeatherPlugin.self) { restarted.makePlugin() }
    await settle()
    await restarted.elapse(7200)

    #expect(created == 1)
    #expect(restarted.factoryCalls == 0)
    #expect(restarted.hub.plugins.activePlugin(WeatherHarness.id) == nil)
    #expect(http.requestCount == 0)
    #expect(harness.locator.authorizationRequests == 0)
    #expect(restarted.locator.authorizationRequests == 0)
    #expect(restarted.clock.sleeperCount == 0)
  }

  @Test func theViewAppearingFetchesOnceAndThenSleepsUntilDue() async throws {
    let (model, _) = try await harness.startWithBerlinVisible()

    #expect(http.requestCount == 1)
    #expect(harness.temperature(model) == 3.4)
    #expect(model.failure == nil)
    #expect(harness.clock.sleeperCount == 1)
    guard case .data(_, _, let badge) = model.display else {
      Issue.record("Expected data")
      return
    }
    #expect(badge == .none)
  }

  @Test func theRequestCarriesTheRoundedCoordinatesOfTheChosenCity() async throws {
    _ = try await harness.startWithBerlinVisible()

    let url = try #require(http.requests.first?.url)
    let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
    #expect(query.first { $0.name == "latitude" }?.value == "52.52")
    #expect(query.first { $0.name == "longitude" }?.value == "13.41")
    #expect(url.host == "api.open-meteo.com")
  }

  // MARK: Refresh interval and visibility

  @Test func aVisibleViewRefreshesExactlyEveryThirtyMinutes() async throws {
    _ = try await harness.startWithBerlinVisible()

    await harness.elapse(1799)
    #expect(http.requestCount == 1)
    await harness.elapse(1)
    #expect(http.requestCount == 2)
    await harness.elapse(1799)
    #expect(http.requestCount == 2)
    await harness.elapse(1)
    #expect(http.requestCount == 3)
  }

  @Test func hidingTheViewStopsEverythingAndNothingHappensWhileHidden() async throws {
    let (model, view) = try await harness.startWithBerlinVisible()
    model.viewDidDisappear(view)
    await settle()

    #expect(model.isLoopRunning == false)
    #expect(harness.clock.sleeperCount == 0)
    await harness.elapse(3 * 3600)
    #expect(http.requestCount == 1)
  }

  @Test func showingTheViewAgainWithinTheIntervalMakesNoRequest() async throws {
    let (model, view) = try await harness.startWithBerlinVisible()
    model.viewDidDisappear(view)
    await harness.elapse(1200)
    model.viewDidAppear(UUID())
    await settle()

    #expect(http.requestCount == 1)
    // It sleeps until the data is due, which is 10 minutes from now.
    #expect(harness.clock.sleeperCount == 1)
    await harness.elapse(599)
    #expect(http.requestCount == 1)
    await harness.elapse(1)
    #expect(http.requestCount == 2)
  }

  @Test func showingTheViewWhenRefreshIsDueFetchesAtOnce() async throws {
    let (model, view) = try await harness.startWithBerlinVisible()
    model.viewDidDisappear(view)
    await harness.elapse(1800)
    #expect(http.requestCount == 1)

    model.viewDidAppear(UUID())
    await settle()

    #expect(http.requestCount == 2)
  }

  @Test func theSecondViewKeepsTheRefreshAliveWhenTheFirstHides() async throws {
    let (model, first) = try await harness.startWithBerlinVisible()
    let second = UUID()
    model.viewDidAppear(second)
    model.viewDidDisappear(first)
    await settle()

    #expect(model.isLoopRunning)
    model.viewDidDisappear(second)
    await settle()
    #expect(!model.isLoopRunning)
  }

  @Test func flippingTabsCannotBurstRequests() async throws {
    http.enqueue(.hold)
    let model = try await harness.start()
    model.choose(WeatherHarness.berlin)
    let first = UUID()
    model.viewDidAppear(first)
    await settle()
    #expect(http.requestCount == 1)
    #expect(http.heldCount == 1)

    // The user leaves and comes back while the first request is still open.
    model.viewDidDisappear(first)
    model.viewDidAppear(UUID())
    await settle()
    #expect(http.requestCount == 1)

    await harness.elapse(59)
    #expect(http.requestCount == 1)
    await harness.elapse(1)
    #expect(http.requestCount == 2)
  }

  // MARK: Offline and errors

  @Test func offlineShowsTheCachedValueWithItsAge() async throws {
    let (model, _) = try await harness.startWithBerlinVisible()
    let fetchedAt = try #require(model.cache?.fetchedAt)
    http.enqueue(.failure(URLError(.notConnectedToInternet)))

    await harness.elapse(1800)

    #expect(model.failure == .offline)
    #expect(model.cache?.fetchedAt == fetchedAt)
    #expect(harness.temperature(model) == 3.4)
    guard case .data(let forecast, let shownAt, let badge) = model.display else {
      Issue.record("Expected the cached forecast")
      return
    }
    #expect(forecast.current?.temperatureC == 3.4)
    #expect(shownAt == fetchedAt)
    #expect(badge == .offline)
    #expect(model.canRetry)
  }

  @Test func anErrorWithoutAnyDataIsAnErrorState() async throws {
    http.enqueue(.response(.status(500)))
    let (model, _) = try await harness.startWithBerlinVisible()

    #expect(model.display == .error(.server(status: 500)))
    #expect(model.cache == nil)
    #expect(model.canRetry)
  }

  @Test func anErrorWithDataIsNeverPresentedAsFresh() async throws {
    let (model, _) = try await harness.startWithBerlinVisible()
    http.enqueue(.response(.status(503)))

    await harness.elapse(1800)

    guard case .data(_, _, let badge) = model.display else {
      Issue.record("Expected data")
      return
    }
    #expect(badge == .failed(.server(status: 503)))
  }

  @Test func unreadableAnswersAreFailuresAndKeepTheLastGoodForecast() async throws {
    let (model, _) = try await harness.startWithBerlinVisible()
    http.enqueue(.response(.ok("not json")))

    await harness.elapse(1800)

    #expect(model.failure == .badResponse)
    #expect(harness.temperature(model) == 3.4)
  }

  @Test func dataThatIsDueButNotYetRefreshedIsOutdatedNotFresh() async throws {
    let (model, view) = try await harness.startWithBerlinVisible()
    model.viewDidDisappear(view)
    await harness.elapse(1900)

    guard case .data(_, _, let badge) = model.display else {
      Issue.record("Expected data")
      return
    }
    #expect(badge == .outdated)
    #expect(model.failure == nil)
  }

  @Test func aDayOldForecastIsNoLongerShownAsWeather() async throws {
    let (model, view) = try await harness.startWithBerlinVisible()
    model.viewDidDisappear(view)
    await harness.elapse(25 * 3600)

    #expect(model.display == .loading)
  }

  @Test func recoveryClearsTheFailure() async throws {
    http.enqueue(.failure(URLError(.timedOut)))
    let (model, _) = try await harness.startWithBerlinVisible()
    #expect(model.failure == .timeout)

    await harness.elapse(60)

    #expect(model.failure == nil)
    #expect(harness.temperature(model) == 3.4)
    #expect(model.refresh.failures == 0)
  }

  // MARK: Backoff

  @Test func failuresBackOffAndASuccessResetsTheSchedule() async throws {
    http.enqueue(
      .response(.status(500)), .response(.status(500)), .response(.status(500)))
    let (model, _) = try await harness.startWithBerlinVisible()
    #expect(http.requestCount == 1)

    await harness.elapse(59)
    #expect(http.requestCount == 1)
    await harness.elapse(1)  // 1 minute after the first failure
    #expect(http.requestCount == 2)
    await harness.elapse(119)
    #expect(http.requestCount == 2)
    await harness.elapse(1)  // 2 minutes after the second
    #expect(http.requestCount == 3)
    await harness.elapse(239)
    #expect(http.requestCount == 3)
    await harness.elapse(1)  // 4 minutes after the third, which now succeeds
    #expect(http.requestCount == 4)
    #expect(model.failure == nil)

    // Back on the regular schedule.
    await harness.elapse(1799)
    #expect(http.requestCount == 4)
    await harness.elapse(1)
    #expect(http.requestCount == 5)
  }

  @Test func aRateLimitHoldsTheNextAttemptUntilRetryAfter() async throws {
    http.enqueue(.response(.status(429, headers: ["Retry-After": "600"])))
    let (model, _) = try await harness.startWithBerlinVisible()
    #expect(model.failure == .rateLimited(until: model.refresh.rateLimitUntil))

    await harness.elapse(599)
    #expect(http.requestCount == 1)
    await harness.elapse(1)
    #expect(http.requestCount == 2)
  }

  @Test func tryAgainEndsTheBackoffButNotTheSpacing() async throws {
    http.enqueue(.response(.status(500)), .response(.status(500)))
    let (model, _) = try await harness.startWithBerlinVisible()
    await harness.elapse(60)  // the second failure: the next automatic attempt is 120 s away
    #expect(http.requestCount == 2)

    await harness.elapse(10)
    model.retry()
    await settle()
    // Spacing: the last attempt was 10 s ago, so the retry waits for the other 50.
    #expect(http.requestCount == 2)
    await harness.elapse(49)
    #expect(http.requestCount == 2)
    await harness.elapse(1)
    #expect(http.requestCount == 3)
    #expect(model.failure == nil)
  }

  @Test func tryAgainDoesNotOverrideARateLimit() async throws {
    http.enqueue(.response(.status(429, headers: ["Retry-After": "600"])))
    let (model, _) = try await harness.startWithBerlinVisible()

    await harness.elapse(120)
    model.retry()
    await harness.elapse(120)

    #expect(http.requestCount == 1)
    await harness.elapse(360)
    #expect(http.requestCount == 2)
  }

  @Test func tryAgainWhileAFetchIsOpenDoesNothing() async throws {
    http.enqueue(.hold)
    let model = try await harness.start()
    model.choose(WeatherHarness.berlin)
    model.viewDidAppear(UUID())
    await settle()

    model.retry()
    await settle()

    #expect(http.requestCount == 1)
  }

  // MARK: Clock

  @Test func aClockMovedBackDoesNotSilenceOrFreshenTheData() async throws {
    let (model, view) = try await harness.startWithBerlinVisible()
    model.viewDidDisappear(view)
    harness.clock.setBack(by: 3600)

    guard case .data(_, _, let badge) = model.display else {
      Issue.record("Expected data")
      return
    }
    #expect(badge == .outdated)

    model.viewDidAppear(UUID())
    await settle()
    #expect(http.requestCount == 2)
  }

  // MARK: Units

  @Test func changingTheUnitAsksTheServerForNothingAndIsRemembered() async throws {
    let (model, _) = try await harness.startWithBerlinVisible()
    #expect(model.unit == .celsius)

    model.setUnit(.fahrenheit)
    await settle()
    #expect(model.unit == .fahrenheit)
    #expect(http.requestCount == 1)
    #expect(model.cache?.forecast.current?.temperatureC == 3.4)

    let restarted = try await harness.restart()
    #expect(restarted.preferences.unit == .fahrenheit)
  }

  @Test func automaticFollowsTheMacsRegionAndTheSettingOverridesIt() async throws {
    let model = try await harness.start()
    harness.fahrenheit.isOn = true
    #expect(model.unit == .fahrenheit)

    model.setUnit(.celsius)
    #expect(model.unit == .celsius)
    model.setUnit(.automatic)
    harness.fahrenheit.isOn = false
    #expect(model.unit == .celsius)
  }

  // MARK: Stored data

  @Test func theLastGoodForecastSurvivesARestartAndIsShownWithItsAgeBeforeAnyRequest() async throws
  {
    let (model, view) = try await harness.startWithBerlinVisible()
    let fetchedAt = try #require(model.cache?.fetchedAt)
    model.viewDidDisappear(view)
    await harness.elapse(600)

    let restarted = try await harness.restart()

    #expect(http.requestCount == 1)
    #expect(restarted.cache?.fetchedAt == fetchedAt)
    #expect(harness.temperature(restarted) == 3.4)
    guard case .data(_, _, let badge) = restarted.display else {
      Issue.record("Expected data")
      return
    }
    #expect(badge == .none)
  }

  @Test func aStoredForecastOfAnotherPlaceIsIgnored() async throws {
    _ = try await harness.startWithBerlinVisible()
    let key = "plugin.\(WeatherHarness.id).\(WeatherModel.preferencesKey)"
    var other = WeatherPreferences()
    other.place = WeatherHarness.paris.saved()
    harness.store.setData(try JSONEncoder().encode(other), forKey: key)

    let restarted = try await harness.restart()

    #expect(restarted.place?.name == "Paris")
    #expect(restarted.cache == nil)
  }

  @Test func damagedStoredValuesFallBackToDefaults() async throws {
    let prefix = "plugin.\(WeatherHarness.id)."
    harness.store.setData(Data("{ nonsense".utf8), forKey: prefix + WeatherModel.preferencesKey)
    harness.store.setData(Data("[1,2]".utf8), forKey: prefix + WeatherModel.cacheKey)

    let model = try await harness.start()

    #expect(model.place == nil)
    #expect(model.cache == nil)
    #expect(model.preferences.unit == .automatic)
    #expect(model.display == .needsPlace)
  }

  @Test func preferencesWithUnknownValuesKeepWhatTheyCanRead() async throws {
    let prefix = "plugin.\(WeatherHarness.id)."
    harness.store.setData(
      Data(#"{"unit": "kelvin", "place": {"id": "x"}, "extra": 1}"#.utf8),
      forKey: prefix + WeatherModel.preferencesKey)

    let model = try await harness.start()

    #expect(model.preferences.unit == .automatic)
    #expect(model.place == nil)
  }

  // MARK: Stopping

  @Test func stoppingCancelsTheOpenRequestAndDropsALateAnswer() async throws {
    http.enqueue(.hold)
    let model = try await harness.start()
    model.choose(WeatherHarness.berlin)
    model.viewDidAppear(UUID())
    await settle()
    #expect(http.heldCount == 1)

    harness.disable()
    http.release(.success(.ok(WeatherFixtures.nightWithGaps)))
    await settle()

    #expect(model.cache == nil)
    #expect(model.failure == nil)
    #expect(model.isFetching == false)
    // Nothing was written after the stop either.
    harness.enable()
    await settle()
    let again = try harness.model()
    #expect(again.cache == nil)
    #expect(harness.clock.sleeperCount == 0)
  }

  @Test func stoppingLeavesNoTaskAndNoLaterRequest() async throws {
    _ = try await harness.startWithBerlinVisible()
    #expect(harness.clock.sleeperCount == 1)

    harness.disable()
    await settle()
    await harness.elapse(4 * 3600)

    #expect(harness.clock.sleeperCount == 0)
    #expect(http.requestCount == 1)
  }

  @Test func aLateAnswerForAPlaceThatWasLeftIsDropped() async throws {
    http.enqueue(.hold)
    let model = try await harness.start()
    model.choose(WeatherHarness.berlin)
    model.viewDidAppear(UUID())
    await settle()
    #expect(http.heldCount == 1)

    // Another city is chosen while Berlin's request is open; its own request is answered at once.
    model.choose(WeatherHarness.paris)
    await settle()
    #expect(http.requestCount == 2)
    #expect(model.cache?.place.name == "Paris")

    http.release(.success(.ok(WeatherFixtures.nightWithGaps)))
    await settle()

    #expect(model.cache?.place.name == "Paris")
    #expect(harness.temperature(model) == 3.4)
  }

  @Test func theWholeCyclePublishesNoLiveActivityAndNoCommand() async throws {
    let (model, _) = try await harness.startWithBerlinVisible()
    await harness.elapse(1800)
    model.setUnit(.fahrenheit)

    #expect(harness.hub.activities.ranked.isEmpty)
    #expect(harness.hub.commands.search("").isEmpty)
  }
}
