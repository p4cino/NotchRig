import Foundation
import NotchPluginSDK
import Observation

/// What the model needs to know about the Mac beyond the clock.
struct WeatherEnvironment: Sendable {
  var usesFahrenheit: @Sendable () -> Bool

  static let system = Self(
    usesFahrenheit: { TemperatureUnitSetting.localeUsesFahrenheit(.autoupdatingCurrent) })
}

/// The chosen place, its last good forecast, and the one task that refreshes it.
///
/// Nothing runs until something asks for it. `init` reads two stored values and does no I/O.
/// A single sleeping task exists only while the plugin is active, the view is on screen and a
/// place is chosen: it fetches when the data is due and sleeps until it is due again. Hiding the
/// view cancels it, so there is no timer and no request while the notch is closed. Searching for a
/// city and "Use my location" are the user's own actions and run once per press.
@Observable
@MainActor
final class WeatherModel {
  enum SearchState: Equatable {
    case idle
    case searching
    case results([GeoPlace])
    case empty
    case failed(WeatherError)
  }

  enum LocationStatus: Equatable {
    case idle
    case locating
    case denied
    case restricted
    case failed
  }

  static let preferencesKey = "preferences"
  static let cacheKey = "cache"
  static let locationSettings = URL(
    string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")

  private(set) var preferences: WeatherPreferences
  private(set) var cache: CachedForecast?
  /// The last attempt's error. `nil` after a success.
  private(set) var failure: WeatherError?
  private(set) var isFetching = false
  private(set) var search = SearchState.idle
  private(set) var locationStatus = LocationStatus.idle

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let session: WeatherHTTPSession
  @ObservationIgnored private let locator: any LocationProvider
  @ObservationIgnored private let clock: WeatherClock
  @ObservationIgnored private let environment: WeatherEnvironment
  @ObservationIgnored private let open: @MainActor @Sendable (URL) -> Void
  @ObservationIgnored private(set) var refresh = RefreshState()
  @ObservationIgnored private var visibleViews: Set<UUID> = []
  @ObservationIgnored private var loopTask: Task<Void, Never>?
  @ObservationIgnored private var searchTask: Task<Void, Never>?
  @ObservationIgnored private var locateTask: Task<Void, Never>?
  /// Bumped whenever a task is replaced or the model stops, so a stale one recognises itself.
  @ObservationIgnored private var loopGeneration = 0
  @ObservationIgnored private var searchGeneration = 0
  @ObservationIgnored private var locateGeneration = 0
  @ObservationIgnored private var isStopped = false

  init(
    context: PluginContext,
    http: any WeatherHTTPClient,
    locator: any LocationProvider,
    clock: WeatherClock,
    environment: WeatherEnvironment,
    open: @escaping @MainActor @Sendable (URL) -> Void
  ) {
    self.context = context
    self.session = WeatherHTTPSession(client: http)
    self.locator = locator
    self.clock = clock
    self.environment = environment
    self.open = open
    let preferences: WeatherPreferences =
      context.preference(forKey: Self.preferencesKey) ?? WeatherPreferences()
    self.preferences = preferences
    // A forecast belongs to one place: a stored one for another place is ignored.
    if let place = preferences.place,
      let stored: CachedForecast = context.preference(forKey: Self.cacheKey),
      stored.place.id == place.id
    {
      cache = stored
      refresh.fetchedAt = stored.fetchedAt
    }
  }

  // MARK: What the view shows

  var place: SavedPlace? { preferences.place }

  var unit: TemperatureUnit {
    preferences.unit.resolved(usesFahrenheitByDefault: environment.usesFahrenheit())
  }

  var display: WeatherDisplay {
    WeatherDisplay.make(
      hasPlace: preferences.place != nil, cache: cache, failure: failure, isFetching: isFetching,
      now: clock.now())
  }

  /// The view offers "Try again" for these.
  var canRetry: Bool {
    switch display {
    case .error: true
    case .data(_, _, let badge): badge != .none && badge != .refreshing
    case .needsPlace, .loading: false
    }
  }

  var now: Date { clock.now() }

  /// True while the refresh task exists. Tests use it to prove that a hidden plugin has none.
  var isLoopRunning: Bool { loopTask != nil }

  // MARK: Visibility

  /// Called by the view's `onAppear`. `id` identifies the view instance, so an old view that
  /// disappears after its replacement appeared does not switch the refresh off.
  func viewDidAppear(_ id: UUID) {
    guard !isStopped else { return }
    visibleViews.insert(id)
    reconcileLoop()
  }

  func viewDidDisappear(_ id: UUID) {
    guard !isStopped else { return }
    visibleViews.remove(id)
    reconcileLoop()
  }

  // MARK: Settings

  func setUnit(_ unit: TemperatureUnitSetting) {
    guard !isStopped, unit != preferences.unit else { return }
    // Forecasts are stored in Celsius, so a unit is a display choice and asks the server nothing.
    preferences.unit = unit
    savePreferences()
  }

  /// Forgets the place and its forecast. The data is gone from disk, not only from the screen.
  func forgetPlace() {
    guard !isStopped else { return }
    apply(place: nil)
  }

  /// The user wants another try now. It ends the pause after a failure; the minimum spacing
  /// between attempts and a pause the server asked for remain.
  func retry() {
    guard !isStopped, preferences.place != nil, !isFetching else { return }
    refresh.clearBackoff()
    stopLoop()
    reconcileLoop()
  }

  // MARK: Refresh

  private func reconcileLoop() {
    let shouldRun = !isStopped && !visibleViews.isEmpty && preferences.place != nil
    if shouldRun {
      guard loopTask == nil else { return }
      loopGeneration += 1
      let generation = loopGeneration
      loopTask = context.run { [weak self] in await self?.runLoop(generation: generation) }
    } else {
      stopLoop()
    }
  }

  private func stopLoop() {
    loopGeneration += 1
    loopTask?.cancel()
    loopTask = nil
    isFetching = false
  }

  private func isCurrentLoop(_ generation: Int) -> Bool {
    !isStopped && generation == loopGeneration && !Task.isCancelled
  }

  /// Fetch when due, then sleep until due again. The wake-up re-reads the clock, so a clock that
  /// jumped is noticed.
  private func runLoop(generation: Int) async {
    while isCurrentLoop(generation) {
      guard let place = preferences.place else { return }
      let now = clock.now()
      let wait = refresh.nextAutomaticAttempt(now: now).timeIntervalSince(now)
      if wait > 0 {
        do {
          try await clock.sleep(wait)
        } catch {
          return
        }
        continue
      }
      await fetch(place: place, generation: generation)
    }
  }

  private func fetch(place: SavedPlace, generation: Int) async {
    let attemptTime = clock.now()
    // Counted before the request, so that cancelling it does not make the next one free.
    refresh.recordAttempt(at: attemptTime)
    isFetching = true
    let outcome: Result<Forecast, WeatherError>
    do {
      let forecast = try await Self.loadForecast(
        OpenMeteo.forecastURL(for: place.coordinate), session: session, now: attemptTime)
      outcome = .success(forecast)
    } catch is CancellationError {
      // Not ours when the loop is still current: the transfer was cancelled from outside.
      if isCurrentLoop(generation) { isFetching = false }
      return
    } catch let error as WeatherError {
      outcome = .failure(error)
    } catch {
      outcome = .failure(.network)
    }
    // Late answers end here: before any state changes, and before anything is stored.
    guard isCurrentLoop(generation), preferences.place?.id == place.id else { return }
    isFetching = false
    let now = clock.now()
    switch outcome {
    case .success(let forecast):
      let entry = CachedForecast(place: place, fetchedAt: now, forecast: forecast)
      cache = entry
      failure = nil
      refresh.recordSuccess(fetchedAt: now)
      saveCache()
    case .failure(let error):
      failure = error
      refresh.recordFailure(error, at: now)
    }
  }

  private nonisolated static func loadForecast(
    _ url: URL, session: WeatherHTTPSession, now: Date
  ) async throws -> Forecast {
    try OpenMeteo.parseForecast(try await session.get(url, now: now))
  }

  // MARK: Choosing a place

  /// Looks the text up. Called when the user submits it, never per keystroke.
  func searchCities(_ text: String) {
    guard !isStopped else { return }
    searchTask?.cancel()
    searchTask = nil
    searchGeneration += 1
    guard let url = OpenMeteo.geocodingURL(query: text) else {
      search = .idle
      return
    }
    search = .searching
    let generation = searchGeneration
    searchTask = context.run { [weak self] in await self?.runSearch(url, generation: generation) }
  }

  func clearSearch() {
    guard !isStopped else { return }
    searchTask?.cancel()
    searchTask = nil
    searchGeneration += 1
    search = .idle
  }

  private func runSearch(_ url: URL, generation: Int) async {
    let outcome: Result<[GeoPlace], WeatherError>
    do {
      outcome = .success(
        try await Self.loadPlaces(url, session: session, now: clock.now()))
    } catch is CancellationError {
      if !isStopped, generation == searchGeneration, !Task.isCancelled {
        searchTask = nil
        search = .idle
      }
      return
    } catch let error as WeatherError {
      outcome = .failure(error)
    } catch {
      outcome = .failure(.network)
    }
    guard !isStopped, !Task.isCancelled, generation == searchGeneration else { return }
    searchTask = nil
    switch outcome {
    case .success(let places): search = places.isEmpty ? .empty : .results(places)
    case .failure(let error): search = .failed(error)
    }
  }

  private nonisolated static func loadPlaces(
    _ url: URL, session: WeatherHTTPSession, now: Date
  ) async throws -> [GeoPlace] {
    try OpenMeteo.parseGeocoding(try await session.get(url, now: now))
  }

  /// Picks a search result. The forecast is fetched by the refresh task, at once if the view is
  /// on screen and otherwise when it next appears.
  func choose(_ result: GeoPlace) {
    guard !isStopped, let saved = result.saved() else { return }
    apply(place: saved)
  }

  /// The one place where the chosen place changes: its old forecast and failures are dropped.
  private func apply(place: SavedPlace?) {
    stopLoop()
    cancelSearch()
    cancelLocating()
    preferences.place = place
    savePreferences()
    cache = nil
    saveCache()
    failure = nil
    refresh = RefreshState()
    reconcileLoop()
  }

  private func cancelSearch() {
    searchTask?.cancel()
    searchTask = nil
    searchGeneration += 1
    search = .idle
  }

  // MARK: Current location

  /// The user pressed "Use my location": ask for permission if needed, take one fix, keep it as
  /// the place. Nothing here runs without that press, and the manager is gone afterwards.
  func useMyLocation() {
    guard !isStopped, locationStatus != .locating else { return }
    locationStatus = .locating
    locateGeneration += 1
    let generation = locateGeneration
    locateTask = context.run { [weak self] in await self?.runLocate(generation: generation) }
  }

  /// Gives up a pending prompt or fix.
  func cancelLocating() {
    locateTask?.cancel()
    locateTask = nil
    locateGeneration += 1
    if locationStatus == .locating {
      locationStatus = .idle
      locator.cancel()
    }
  }

  func openLocationSettings() {
    Self.locationSettings.map(open)
  }

  private func runLocate(generation: Int) async {
    var authorization = LocationAuthorization.undetermined
    var coordinate: RoundedCoordinate?
    var status = LocationStatus.failed
    do {
      let locator = self.locator
      let isGranted = try await context.requestAccess(to: .location) {
        authorization = await locator.requestAuthorization()
        return authorization == .authorized
      }
      try Task.checkCancellation()
      if isGranted {
        let fix = try await locator.requestFix()
        coordinate = RoundedCoordinate(latitude: fix.latitude, longitude: fix.longitude)
      } else if authorization == .restricted {
        status = .restricted
      } else if authorization == .denied {
        status = .denied
      }
    } catch is CancellationError {
      return
    } catch PluginContextError.inactive {
      return
    } catch LocationError.denied {
      status = .denied
    } catch {
      status = .failed
    }
    guard !isStopped, !Task.isCancelled, generation == locateGeneration else { return }
    locateTask = nil
    if let coordinate {
      apply(place: .located(at: coordinate))
      locationStatus = .idle
    } else {
      locationStatus = status
    }
  }

  // MARK: Lifecycle and storage

  /// Cancels everything and releases the location manager. Synchronous; nothing arrives later.
  func stop() {
    guard !isStopped else { return }
    isStopped = true
    loopGeneration += 1
    searchGeneration += 1
    locateGeneration += 1
    loopTask?.cancel()
    searchTask?.cancel()
    locateTask?.cancel()
    loopTask = nil
    searchTask = nil
    locateTask = nil
    locator.cancel()
    visibleViews.removeAll()
    isFetching = false
    search = .idle
    locationStatus = .idle
  }

  private func savePreferences() {
    try? context.setPreference(preferences, forKey: Self.preferencesKey)
  }

  /// An absent forecast is stored as `null`, which reads back as "none".
  private func saveCache() {
    try? context.setPreference(cache, forKey: Self.cacheKey)
  }
}
