import Foundation
import Testing

@testable import PluginWeather

struct RefreshStateTests {
  private let start = Date(timeIntervalSinceReferenceDate: 10_000)

  @Test func withoutDataTheFirstAttemptIsDueAtOnce() {
    #expect(RefreshState().nextAutomaticAttempt(now: start) == start)
  }

  @Test func dataIsDueExactlyThirtyMinutesAfterItWasFetched() {
    var state = RefreshState()
    state.recordSuccess(fetchedAt: start)

    #expect(state.nextAutomaticAttempt(now: start) == start.addingTimeInterval(1800))
    #expect(
      state.nextAutomaticAttempt(now: start.addingTimeInterval(1799))
        == start.addingTimeInterval(1800))
    #expect(
      state.nextAutomaticAttempt(now: start.addingTimeInterval(1900))
        == start.addingTimeInterval(1800))
  }

  @Test func freshMeansUnderThirtyMinutesAndNotNegative() {
    #expect(RefreshState.isFresh(fetchedAt: start, now: start))
    #expect(RefreshState.isFresh(fetchedAt: start, now: start.addingTimeInterval(1799.9)))
    #expect(!RefreshState.isFresh(fetchedAt: start, now: start.addingTimeInterval(1800)))
    // The clock moved back: an age below zero is never fresh.
    #expect(!RefreshState.isFresh(fetchedAt: start, now: start.addingTimeInterval(-1)))
  }

  @Test func aFetchTimeFarInTheFutureMeansTheClockMovedBackAndIsDueNow() {
    var state = RefreshState()
    state.recordSuccess(fetchedAt: start.addingTimeInterval(3600))

    #expect(state.nextAutomaticAttempt(now: start) == start)
    // A small difference is only skew.
    var skewed = RefreshState()
    skewed.recordSuccess(fetchedAt: start.addingTimeInterval(60))
    #expect(skewed.nextAutomaticAttempt(now: start) == start.addingTimeInterval(1860))
  }

  @Test func theSpacingBetweenAttemptsAppliesToEveryAttempt() {
    var state = RefreshState()
    state.recordAttempt(at: start)

    #expect(state.nextAutomaticAttempt(now: start) == start.addingTimeInterval(60))
    // Once the spacing has passed there is nothing left to wait for.
    #expect(
      state.nextAutomaticAttempt(now: start.addingTimeInterval(61)) == start.addingTimeInterval(61))
  }

  @Test func anAttemptInTheFutureOwesNoSpacing() {
    var state = RefreshState()
    state.recordAttempt(at: start.addingTimeInterval(7200))

    #expect(state.nextAutomaticAttempt(now: start) == start)
  }

  @Test func backoffDoublesFromOneMinuteAndStopsAtThirty() {
    #expect(
      (1...8).map { RefreshState.backoff(failures: $0) } == [
        60, 120, 240, 480, 960, 1800, 1800, 1800,
      ])
    #expect(RefreshState.backoff(failures: 0) == 60)
    #expect(RefreshState.backoff(failures: 10_000) == 1800)
  }

  @Test func failuresPushTheNextAttemptOutAndASuccessResetsThem() {
    var state = RefreshState()
    state.recordAttempt(at: start)
    state.recordFailure(.network, at: start)
    #expect(state.nextAutomaticAttempt(now: start) == start.addingTimeInterval(60))

    let second = start.addingTimeInterval(60)
    state.recordAttempt(at: second)
    state.recordFailure(.network, at: second)
    #expect(state.nextAutomaticAttempt(now: second) == second.addingTimeInterval(120))

    state.recordSuccess(fetchedAt: second.addingTimeInterval(120))
    #expect(state.failures == 0)
    #expect(state.backoffUntil == nil)
    #expect(
      state.nextAutomaticAttempt(now: second.addingTimeInterval(120))
        == second.addingTimeInterval(120 + 1800))
  }

  @Test func theServersPauseIsHonoredButBounded() {
    var state = RefreshState()
    state.recordFailure(.rateLimited(until: start.addingTimeInterval(900)), at: start)
    #expect(state.nextAutomaticAttempt(now: start) == start.addingTimeInterval(900))

    var forever = RefreshState()
    forever.recordFailure(.rateLimited(until: start.addingTimeInterval(86_400)), at: start)
    #expect(forever.nextAutomaticAttempt(now: start) == start.addingTimeInterval(3600))

    var unknown = RefreshState()
    unknown.recordFailure(.rateLimited(until: nil), at: start)
    #expect(unknown.nextAutomaticAttempt(now: start) == start.addingTimeInterval(300))

    var tiny = RefreshState()
    tiny.recordFailure(.rateLimited(until: start), at: start)
    #expect(tiny.nextAutomaticAttempt(now: start) == start.addingTimeInterval(60))
  }

  @Test func retryEndsTheBackoffButNotTheSpacingOrTheServersPause() {
    var state = RefreshState()
    state.recordAttempt(at: start)
    state.recordFailure(.server(status: 500), at: start)
    state.clearBackoff()
    #expect(state.nextAutomaticAttempt(now: start) == start.addingTimeInterval(60))

    var limited = RefreshState()
    limited.recordAttempt(at: start)
    limited.recordFailure(.rateLimited(until: start.addingTimeInterval(600)), at: start)
    limited.clearBackoff()
    #expect(limited.nextAutomaticAttempt(now: start) == start.addingTimeInterval(600))
  }
}

struct WeatherDisplayTests {
  private let now = Date(timeIntervalSinceReferenceDate: 100_000)
  private let place = GeoPlace(
    id: 1, name: "Berlin", region: nil, country: nil, latitude: 52.5, longitude: 13.4
  ).saved()
  private let forecast = Forecast(
    current: CurrentWeather(temperatureC: 3, code: 3, isDay: true), days: [], utcOffsetSeconds: 0)

  private func cache(age: TimeInterval) throws -> CachedForecast {
    CachedForecast(
      place: try #require(place), fetchedAt: now.addingTimeInterval(-age), forecast: forecast)
  }

  private func display(
    cache: CachedForecast?, failure: WeatherError? = nil, isFetching: Bool = false,
    hasPlace: Bool = true
  ) -> WeatherDisplay {
    WeatherDisplay.make(
      hasPlace: hasPlace, cache: cache, failure: failure, isFetching: isFetching, now: now)
  }

  @Test func noPlaceNeedsAPlaceWhateverElseIsKnown() throws {
    #expect(display(cache: try cache(age: 1), hasPlace: false) == .needsPlace)
  }

  @Test func freshDataHasNoBadge() throws {
    let entry = try cache(age: 600)

    #expect(display(cache: entry) == .data(forecast, fetchedAt: entry.fetchedAt, badge: .none))
  }

  @Test func dataOlderThanTheIntervalIsNeverShownAsFresh() throws {
    for age in [1800.0, 4000, 80_000] {
      let entry = try cache(age: age)
      #expect(
        display(cache: entry) == .data(forecast, fetchedAt: entry.fetchedAt, badge: .outdated))
    }
  }

  @Test func anAgeBelowZeroIsNotFresh() throws {
    let entry = try cache(age: -60)

    #expect(display(cache: entry) == .data(forecast, fetchedAt: entry.fetchedAt, badge: .outdated))
  }

  @Test func offlineKeepsTheValueAndSaysSo() throws {
    let entry = try cache(age: 3600)

    #expect(
      display(cache: entry, failure: .offline)
        == .data(forecast, fetchedAt: entry.fetchedAt, badge: .offline))
  }

  @Test func otherFailuresKeepTheValueWithTheReason() throws {
    let entry = try cache(age: 3600)

    #expect(
      display(cache: entry, failure: .server(status: 500))
        == .data(forecast, fetchedAt: entry.fetchedAt, badge: .failed(.server(status: 500))))
  }

  @Test func aFetchInProgressShowsAsRefreshing() throws {
    let entry = try cache(age: 3600)

    #expect(
      display(cache: entry, failure: .offline, isFetching: true)
        == .data(forecast, fetchedAt: entry.fetchedAt, badge: .refreshing))
  }

  @Test func withoutDataAFailureIsAnErrorAndOtherwiseItIsLoading() {
    #expect(display(cache: nil) == .loading)
    #expect(display(cache: nil, failure: .offline) == .error(.offline))
    #expect(display(cache: nil, failure: .offline, isFetching: true) == .loading)
  }

  @Test func dataOlderThanADayIsNotShownAsWeather() throws {
    let old = try cache(age: 24 * 3600 + 1)

    #expect(display(cache: old) == .loading)
    #expect(display(cache: old, failure: .offline) == .error(.offline))
    let edge = try cache(age: 24 * 3600)
    #expect(
      display(cache: edge, failure: .offline)
        == .data(forecast, fetchedAt: edge.fetchedAt, badge: .offline))
  }
}
