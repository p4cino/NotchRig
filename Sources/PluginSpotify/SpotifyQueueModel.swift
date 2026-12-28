import Foundation
import NotchPluginSDK
import Observation
import PluginMediaCore

/// Signs the user in to Spotify and keeps the "Playing Next" list current.
///
/// Nothing happens until the user presses *Sign in*: no request, no listener, no Keychain access.
/// Once signed in, the queue is read only while its list is on screen. While a track plays it is
/// read again every `pollInterval` seconds and on every track change; while nothing plays it is
/// read once when the list appears. There is no timer at rest.
@Observable
@MainActor
final class SpotifyQueueModel {
  enum Connection: Equatable {
    case disconnected
    /// The browser is open and Notch Hub waits for Spotify's answer.
    case connecting
    case connected
  }

  static let connectedKey = "queueConnected"
  /// How long the browser has to come back after the user pressed *Sign in*.
  static let signInTimeout: TimeInterval = 180
  static let pollInterval: TimeInterval = 20
  /// The least time between two reads, however often the player reports changes.
  static let minimumReadSpacing: TimeInterval = 5
  static let maximumBackoff: TimeInterval = 300

  private(set) var connection = Connection.disconnected
  /// Why the last sign-in or read failed. Cleared by the next success or user action.
  private(set) var notice: SpotifyError?

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let settings: SpotifySettings
  @ObservationIgnored private let services: SpotifyServices
  @ObservationIgnored private let account: SpotifyAccount
  @ObservationIgnored private let queue: any SpotifyQueue
  @ObservationIgnored private let clock: MediaClock

  @ObservationIgnored private var onQueue: (@MainActor ([MediaTrack]) -> Void)?
  @ObservationIgnored private var isStopped = false
  @ObservationIgnored private var isVisible = false
  @ObservationIgnored private var isPlaying = false
  @ObservationIgnored private var trackID: String?
  /// Bumped by every sign-in, sign-out and stop, so late results can tell they are obsolete.
  @ObservationIgnored private var generation = 0
  /// The sign-in whose time ran out.
  @ObservationIgnored private var timedOutAttempt: Int?
  @ObservationIgnored private var connectTask: Task<Void, Never>?
  @ObservationIgnored private var disconnectTask: Task<Void, Never>?
  @ObservationIgnored private var pollTask: Task<Void, Never>?
  /// No read starts before this date, also across restarts of the polling.
  @ObservationIgnored private var nextReadAt: Date?
  @ObservationIgnored private var activeSession: (any SpotifyCallbackSession)?

  init(
    context: PluginContext,
    settings: SpotifySettings,
    services: SpotifyServices,
    clock: MediaClock
  ) {
    self.context = context
    self.settings = settings
    self.services = services
    self.clock = clock
    let transport = SpotifyTransport(client: services.http)
    let account = SpotifyAccount(
      transport: transport,
      store: KeychainSpotifyTokenStore(keychain: services.keychain, context: context))
    self.account = account
    queue = SpotifyWebAPI(transport: transport, account: account)
    // A flag, not a Keychain read: `start()` must not touch the Keychain.
    if context.preference(Bool.self, forKey: Self.connectedKey) == true {
      connection = .connected
    }
  }

  var canConnect: Bool {
    connection == .disconnected && settings.clientID != nil
  }

  // MARK: Provider hooks

  func observeQueue(_ onChange: @escaping @MainActor ([MediaTrack]) -> Void) {
    onQueue = onChange
  }

  func setVisible(_ isVisible: Bool) {
    guard self.isVisible != isVisible, !isStopped else { return }
    self.isVisible = isVisible
    reconcilePolling()
  }

  /// What the player reports. Playback or the track changing is the reason to read again.
  func playbackDidChange(_ state: MediaProviderState) {
    let snapshot = state.snapshot
    let playing = snapshot?.isPlaying ?? false
    let track = snapshot?.track.id
    guard playing != isPlaying || track != trackID else { return }
    isPlaying = playing
    trackID = track
    guard !isStopped, isVisible, connection == .connected else { return }
    reconcilePolling()
  }

  /// Cancels everything and makes the model inert. Synchronous: nothing arrives afterwards.
  func stop() {
    isStopped = true
    generation += 1
    connectTask?.cancel()
    connectTask = nil
    pollTask?.cancel()
    pollTask = nil
    activeSession?.close()
    activeSession = nil
    onQueue = nil
  }

  // MARK: Sign in

  /// The user pressed *Sign in*.
  func connect() {
    guard !isStopped, connection == .disconnected else { return }
    guard let clientID = settings.clientID else {
      notice = .notConfigured
      return
    }
    notice = nil
    connection = .connecting
    generation += 1
    let attempt = generation
    let previous = disconnectTask
    connectTask = context.run { [weak self] in
      await previous?.value
      await self?.performConnect(clientID: clientID, attempt: attempt)
    }
  }

  /// The user pressed *Cancel* while the browser was open. A token exchange that was already on
  /// its way is undone, like a disconnect.
  func cancelConnect() {
    guard connection == .connecting else { return }
    endSession(notice: nil)
  }

  private func performConnect(clientID: SpotifyClientID, attempt: Int) async {
    do {
      let session = try await services.listener.open()
      activeSession = session
      defer {
        session.close()
        if attempt == generation { activeSession = nil }
      }
      let authorization = try SpotifyAuthorization(
        clientID: clientID, redirectURI: session.redirectURI, random: services.random)
      guard let url = authorization.authorizationURL(sha256: services.sha256),
        SpotifyEndpoint.isPinned(url)
      else { throw SpotifyError.blockedRequest }
      guard attempt == generation else { return }
      guard services.openURL(url) else { throw SpotifyError.browserUnavailable }

      let callback = try await waitForCallback(
        session, authorization: authorization, attempt: attempt)
      session.close()
      let code = try Self.code(from: callback, authorization: authorization)
      try await account.connect(code: code, authorization: authorization, now: clock.now())
      guard attempt == generation else { return }
      remember(isConnected: true)
      connection = .connected
      notice = nil
      reconcilePolling()
    } catch is CancellationError {
      if attempt == generation { connection = .disconnected }
    } catch {
      guard attempt == generation else { return }
      connection = .disconnected
      notice = (error as? SpotifyError) ?? .authorizationFailed
    }
  }

  /// The first request that belongs to this attempt, or `.timedOut`.
  ///
  /// A timer closes the session when the time is up, which ends the wait.
  private func waitForCallback(
    _ session: any SpotifyCallbackSession, authorization: SpotifyAuthorization, attempt: Int
  ) async throws -> URL {
    let clock = self.clock
    let timer = context.run { [weak self, weak session] in
      do {
        try await clock.sleep(Self.signInTimeout)
      } catch {
        return
      }
      self?.timedOutAttempt = attempt
      session?.close()
    }
    defer { timer.cancel() }
    do {
      return try await session.callback(accepting: { authorization.hasMatchingState($0) })
    } catch is CancellationError {
      if timedOutAttempt == attempt { throw SpotifyError.timedOut }
      throw CancellationError()
    }
  }

  private static func code(
    from callback: URL, authorization: SpotifyAuthorization
  ) throws -> String {
    do {
      return try authorization.code(from: callback)
    } catch SpotifyAuthorization.CallbackError.refused(let reason) {
      throw reason == "access_denied" ? SpotifyError.accessDenied : .authorizationFailed
    } catch {
      throw SpotifyError.authorizationFailed
    }
  }

  // MARK: Sign out

  /// The user pressed *Disconnect*: the tokens leave the Keychain and the list is emptied.
  func disconnect() {
    guard !isStopped else { return }
    endSession(notice: nil)
  }

  private func endSession(notice: SpotifyError?) {
    generation += 1
    pollTask?.cancel()
    pollTask = nil
    nextReadAt = nil
    activeSession?.close()
    activeSession = nil
    let pending = connectTask
    pending?.cancel()
    connection = .disconnected
    self.notice = notice
    remember(isConnected: false)
    onQueue?([])
    let attempt = generation
    let previous = disconnectTask
    disconnectTask = context.run { [weak self, account] in
      // The sign-in task finishes first, so it cannot store tokens after they were removed.
      await pending?.value
      await previous?.value
      do {
        try await account.disconnect()
      } catch is CancellationError {
        return
      } catch {
        guard let self, attempt == generation, self.notice == nil else { return }
        self.notice = .keychain
      }
    }
  }

  private func remember(isConnected: Bool) {
    do {
      try context.setPreference(isConnected, forKey: Self.connectedKey)
    } catch {
      // The plugin is being disabled; the flag no longer matters.
    }
  }

  // MARK: Reading the queue

  private func reconcilePolling() {
    pollTask?.cancel()
    pollTask = nil
    guard !isStopped, isVisible, connection == .connected else { return }
    let attempt = generation
    pollTask = context.run { [weak self] in
      await self?.poll(attempt: attempt)
    }
  }

  private func poll(attempt: Int) async {
    var failures = 0
    while !Task.isCancelled, attempt == generation {
      if let wait = nextReadAt?.timeIntervalSince(clock.now()), wait > 0 {
        do {
          // Clamped: the wall clock may have been set back since `nextReadAt` was stored.
          try await clock.sleep(min(wait, Self.maximumBackoff))
        } catch {
          return
        }
        guard !Task.isCancelled, attempt == generation else { return }
      }
      nextReadAt = clock.now().addingTimeInterval(Self.minimumReadSpacing)
      let delay: TimeInterval?
      do {
        let tracks = try await readQueue()
        guard !Task.isCancelled, attempt == generation else { return }
        failures = 0
        notice = nil
        onQueue?(tracks)
        delay = isPlaying ? Self.pollInterval : nil
      } catch is CancellationError {
        return
      } catch {
        guard !Task.isCancelled, attempt == generation else { return }
        let failure = (error as? SpotifyError) ?? .network
        if failure.requiresSignIn {
          endSession(notice: failure)
          return
        }
        notice = failure
        failures += 1
        if case .rateLimited = failure {
          nextReadAt = clock.now().addingTimeInterval(
            Self.backoff(after: failure, failures: failures))
        }
        // What retrying cannot fix waits for the next appearance or track change instead.
        delay =
          isPlaying && failure.isTemporary
          ? Self.backoff(after: failure, failures: failures) : nil
      }
      guard let delay else { return }
      do {
        try await clock.sleep(delay)
      } catch {
        return
      }
    }
  }

  private func readQueue() async throws -> [MediaTrack] {
    guard let clientID = settings.clientID else { throw SpotifyError.notConfigured }
    return try await queue.upcoming(clientID: clientID, now: clock.now())
  }

  static func backoff(after failure: SpotifyError, failures: Int) -> TimeInterval {
    if case .rateLimited(let retryAfter) = failure {
      return min(max(retryAfter ?? 60, pollInterval), maximumBackoff)
    }
    return min(pollInterval * pow(2, Double(min(failures, 6))), maximumBackoff)
  }
}
