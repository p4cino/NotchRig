import Foundation
import NotchPluginSDK
import Observation
import PluginKeychain

/// Time, replaceable in tests.
typealias SlackClock = NotchClock

/// Whether a call is on, `nil` when nothing can tell. Read inside an observation.
typealias SlackCallSignal = @MainActor @Sendable () -> Bool?

/// Mentions, the status presets and the polling behind them.
///
/// Nothing here touches the Keychain or the network until the user saved a token **and** either
/// opens the tab, turns mention alerts on, or presses a button that talks to Slack. There is one
/// polling task, started from `context.run`, so disabling the plugin cancels it and nothing can
/// make a request afterwards. Messages live in memory only.
@Observable
@MainActor
final class SlackModel {
  enum Status: Hashable, Sendable {
    case idle
    case loading
    case loaded(at: Date)
    case failed(String)
  }

  static let configurationKey = "configuration"
  static let seenKey = "seen"
  static let refreshCommandKey = "refresh"
  static let markReadCommandKey = "markRead"
  static let clearStatusCommandKey = "clearStatus"
  static let presetCommandPrefix = "preset."
  /// Where the token lives. These names belong to this plugin alone.
  nonisolated static let keychainItem = KeychainItem(
    service: "dev.notchhub.slack", account: "user-token")
  /// Author names that are looked up per poll, so a busy channel cannot cause a burst.
  static let maximumNameLookupsPerPoll = 5
  static let maximumCachedNames = 200
  /// A lookup that keeps failing for an author is given up on after this many polls.
  static let maximumLookupFailures = 3

  private(set) var mentions: [SlackMention] = []
  private(set) var status = Status.idle
  /// Feedback from Settings, the tab or a command.
  private(set) var notice: String?
  private(set) var isBusy = false
  private(set) var presence = SlackPresence.auto
  private(set) var unreadCount = 0
  private(set) var isTabVisible = false
  var configuration: SlackConfiguration {
    didSet {
      // Assigned here, directly, so that observers do not run a second time.
      let valid = configuration.withValidCallPreset()
      if valid != configuration { configuration = valid }
      configurationChanged(from: oldValue)
    }
  }

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let keychain: any KeychainStore
  @ObservationIgnored private let service: any SlackService
  @ObservationIgnored private let clock: SlackClock
  @ObservationIgnored private let isInCall: SlackCallSignal
  @ObservationIgnored private var pollTask: Task<Void, Never>?
  @ObservationIgnored private var pollInterval: TimeInterval?
  /// `false` for the single poll of a Refresh that nothing else wants polling for.
  @ObservationIgnored private var pollRepeats = true
  @ObservationIgnored private var actionTask: Task<Void, Never>?
  @ObservationIgnored private var keychainTask: Task<Void, Never>?
  @ObservationIgnored private var activityTask: Task<Void, Never>?
  /// Bumped whenever polling restarts or stops. A poll that finishes under an older number
  /// belongs to a loop nobody waits for any more and is dropped.
  @ObservationIgnored private var pollGeneration: UInt64 = 0
  /// Bumped whenever the token changes. Work that began under an older token is dropped.
  @ObservationIgnored private var tokenEpoch: UInt64 = 0
  @ObservationIgnored private var actionSerial: UInt64 = 0
  /// True while a token save or removal is in flight. Nothing polls or writes meanwhile: a request
  /// could otherwise read the old token from the Keychain and keep it. Only the newest update
  /// (`updateSerial`) clears it, because an older one may be cancelled before it ever runs.
  @ObservationIgnored private var isUpdatingToken = false
  @ObservationIgnored private var updateSerial: UInt64 = 0
  @ObservationIgnored private var failures = 0
  @ObservationIgnored private var lastPoll: Date?
  @ObservationIgnored private var retryNotBefore: Date?
  /// When `retryNotBefore` was noted. A clock that is set back past it voids the pause.
  @ObservationIgnored private var retryNotedAt: Date?
  /// A problem only the user can fix stops polling until they save a token or press Refresh.
  @ObservationIgnored private var isHalted = false
  /// The token, kept for the session so that a poll does not read the Keychain every time.
  @ObservationIgnored private var token: String?
  @ObservationIgnored private var identity: SlackIdentity?
  /// Observed, so that a name that arrives after the list was drawn appears at once.
  private var names: [String: String] = [:]
  /// Authors whose name could not be looked up. They are not asked about again in this session.
  @ObservationIgnored private var unresolvedAuthors: Set<String> = []
  @ObservationIgnored private var lookupFailures: [String: Int] = [:]
  /// Set when Slack refused every lookup (a missing scope): none is tried again.
  @ObservationIgnored private var areNameLookupsUnavailable = false
  @ObservationIgnored private var seen: SlackSeenState
  @ObservationIgnored private var announcedUpTo: Double = 0
  @ObservationIgnored private var isAlertShown = false
  @ObservationIgnored private var isShutDown = false
  /// Bumped whenever call tracking is armed again or stopped; a late notification is ignored.
  @ObservationIgnored private var callGeneration: UInt64 = 0
  /// What the call signal said last. Meaningful only while the call status is switched on.
  @ObservationIgnored private var isCallOn = false
  /// True once Slack confirmed the status a call set, until the user changes it or it is cleared.
  /// A clear is only ever sent for a status Notch Hub knows it set.
  @ObservationIgnored private var isCallStatusSent = false
  /// The user chose a status during this call: it is theirs, the call does not set or clear one.
  @ObservationIgnored private var isCallStatusOverridden = false
  /// The token was rejected: no call request is sent until the user fixes it. Separate from
  /// `isHalted`, which a poll can also set for reasons that do not concern a status (a missing
  /// search scope).
  @ObservationIgnored private var isCallHalted = false
  /// The one timer of the call status: armed only while a rate-limit pause holds back a request
  /// that is due, gone when the pause ends, the call changes or the plugin stops.
  @ObservationIgnored private var callRetryTask: Task<Void, Never>?
  /// The last request for the call status failed. Nothing retries until something changes (the
  /// signal, the settings, the token, Refresh), so a failure never turns into a loop.
  @ObservationIgnored private var hasCallRequestFailed = false
  /// Rate-limited call requests in a row. After a few the request is left for the user to ask
  /// again, so a service that keeps answering 429 cannot keep it going for ever.
  @ObservationIgnored private var callRateLimitStreak = 0
  static let maximumCallRateLimits = 3

  init(
    context: PluginContext, keychain: any KeychainStore, service: any SlackService,
    clock: SlackClock, isInCall: @escaping SlackCallSignal = { nil }
  ) {
    self.context = context
    self.isInCall = isInCall
    self.keychain = keychain
    self.service = service
    self.clock = clock
    configuration =
      (context.preference(forKey: Self.configurationKey) ?? SlackConfiguration())
      .withValidCallPreset()
    seen = context.preference(forKey: Self.seenKey) ?? SlackSeenState()
  }

  var isPolling: Bool { pollTask != nil }

  // MARK: Lifecycle

  /// Registers the commands, and polls only if the user already asked for alerts. Nothing here
  /// touches the Keychain or the network otherwise.
  func begin() {
    publishCommands()
    reconcile()
    armCallTracking()
  }

  /// Cancels everything the host cannot see. The context is still valid here.
  func shutDown() {
    isShutDown = true
    callGeneration &+= 1
    pollGeneration &+= 1
    tokenEpoch &+= 1
    pollTask?.cancel()
    pollTask = nil
    actionTask?.cancel()
    actionTask = nil
    keychainTask?.cancel()
    keychainTask = nil
    activityTask?.cancel()
    activityTask = nil
    callRetryTask?.cancel()
    callRetryTask = nil
    token = nil
    identity = nil
    mentions = []
    forgetNames()
    context.endActivity(key: SlackActivityPlanner.key)
  }

  // MARK: The tab

  /// The tab came on screen: poll now and every 30 seconds while it stays.
  func tabDidAppear() {
    guard !isShutDown, !isTabVisible else { return }
    isTabVisible = true
    endAlert()
    reconcile()
  }

  /// The tab left the screen. Leaving counts as having read what was there.
  func tabDidDisappear() {
    guard !isShutDown, isTabVisible else { return }
    isTabVisible = false
    markRead()
    reconcile()
  }

  // MARK: Polling

  private func reconcile() {
    guard !isShutDown, !isUpdatingToken else { return }
    let wanted = SlackPollPlanner.interval(
      hasToken: configuration.hasToken, isHalted: isHalted, isTabVisible: isTabVisible,
      alertsEnabled: configuration.mentionAlertsEnabled)
    guard let wanted else {
      if pollTask != nil { stopPolling() }
      return
    }
    // A single poll started by Refresh is replaced: the tab or the alerts want a loop.
    if pollTask != nil, pollInterval == wanted, pollRepeats { return }
    startPolling(interval: wanted)
  }

  private func startPolling(interval: TimeInterval, repeats: Bool = true) {
    stopPolling()
    guard !isShutDown else { return }
    pollInterval = interval
    pollRepeats = repeats
    let generation = pollGeneration
    let clock = clock
    let delay = SlackPollPlanner.initialDelay(
      lastPoll: lastPoll, now: clock.now(), interval: interval)
    pollTask = context.run { [weak self] in
      if delay > 0, (try? await clock.sleep(delay)) == nil {
        self?.pollLoopEnded(generation)
        return
      }
      while !Task.isCancelled {
        // `nil` means the model is gone, or that retrying cannot help until the user acts.
        guard let wait = await self?.pollOnce(generation, interval: interval) else { break }
        if !repeats { break }
        if (try? await clock.sleep(wait)) == nil { break }
      }
      self?.pollLoopEnded(generation)
    }
  }

  /// A loop that ends by itself (rejected token) must not leave `isPolling` set. A loop that was
  /// replaced belongs to an older generation and leaves its successor alone.
  private func pollLoopEnded(_ generation: UInt64) {
    if pollGeneration == generation {
      pollTask = nil
      pollInterval = nil
      pollRepeats = true
    }
  }

  private func stopPolling() {
    pollGeneration &+= 1
    pollTask?.cancel()
    pollTask = nil
    pollInterval = nil
    pollRepeats = true
    // The request that was cancelled will never report back.
    if status == .loading { status = .idle }
  }

  private func isCurrentPoll(_ generation: UInt64) -> Bool {
    !isShutDown && context.isActive && pollGeneration == generation
  }

  /// Polls now, unless Slack asked to be left alone. Also the way out of a halt. When neither the
  /// tab nor the alerts want polling, this is one poll and then silence.
  func refresh() {
    guard !isShutDown else { return }
    guard configuration.hasToken else {
      notice = SlackError.missingToken.description
      return
    }
    guard !isUpdatingToken else {
      notice = L10n.string("The token is being updated. Try again in a moment.")
      return
    }
    if let pause = pauseRemaining() {
      notice = L10n.format(
        "Slack is limiting requests. Notch Hub will ask again at %@.",
        clock.now().addingTimeInterval(pause).formatted(date: .omitted, time: .shortened)
      )
      return
    }
    notice = nil
    isHalted = false
    failures = 0
    hasCallRequestFailed = false
    callRateLimitStreak = 0
    isCallHalted = false
    syncCallStatus()
    guard status != .loading else { return }
    let wanted = SlackPollPlanner.interval(
      hasToken: true, isHalted: false, isTabVisible: isTabVisible,
      alertsEnabled: configuration.mentionAlertsEnabled)
    // `lastPoll` is kept so the planner's minimum spacing still applies: clearing it made every
    // click of Refresh issue another pair of `search.messages` calls, burning Slack's search quota.
    startPolling(interval: wanted ?? SlackPollPlanner.visibleInterval, repeats: wanted != nil)
  }

  /// Seconds left of a pause Slack asked for, or `nil`. Wall-clock dates can move, so the wait is
  /// never longer than the longest pause Slack's limits can ask for.
  private func pauseRemaining() -> TimeInterval? {
    guard let until = retryNotBefore else { return nil }
    let now = clock.now()
    let remaining = min(until.timeIntervalSince(now), SlackPollPlanner.maximumRateLimitWait)
    if remaining <= 0 || retryNotedAt.map({ now < $0 }) == true {
      retryNotBefore = nil
      retryNotedAt = nil
      return nil
    }
    return remaining
  }

  /// Returns the seconds to wait, or `nil` to stop polling.
  private func pollOnce(_ generation: UInt64, interval: TimeInterval) async -> TimeInterval? {
    guard isCurrentPoll(generation) else { return nil }
    // However this poll was started, a rate limit that was announced still holds.
    if let wait = pauseRemaining() { return wait }
    status = .loading
    lastPoll = clock.now()
    let epoch = tokenEpoch
    do {
      let token = try await currentToken(epoch: epoch)
      let identity = try await currentIdentity(token: token, epoch: epoch)
      let found = try await service.mentions(token: token, userID: identity.userID)
      try Task.checkCancellation()
      guard isCurrentPoll(generation), tokenEpoch == epoch else { return nil }
      failures = 0
      retryNotBefore = nil
      status = .loaded(at: clock.now())
      apply(found)
      if let fatal = await resolveNames(token: token, generation: generation, epoch: epoch) {
        guard isCurrentPoll(generation), tokenEpoch == epoch else { return nil }
        return handlePollFailure(fatal, interval: interval)
      }
      return SlackPollPlanner.delay(after: .success, interval: interval, now: clock.now())
    } catch is CancellationError {
      return nil
    } catch PluginContextError.inactive {
      return nil
    } catch {
      // A newer poll owns the state now.
      guard !Task.isCancelled, isCurrentPoll(generation), tokenEpoch == epoch else { return nil }
      return handlePollFailure(error, interval: interval)
    }
  }

  private func handlePollFailure(_ error: any Error, interval: TimeInterval) -> TimeInterval? {
    // Only the cases of `SlackError` have text that is safe to show. Anything else might echo a
    // URL or a header.
    let failure = error as? SlackError ?? .network
    failures += 1
    status = .failed(failure.description)
    noteRateLimit(failure)
    discardTokenIfRejected(failure)
    if failure.needsUserAction { isHalted = true }
    return SlackPollPlanner.delay(
      after: .failure(failure, consecutiveFailures: failures), interval: interval,
      now: clock.now())
  }

  private func noteRateLimit(_ failure: SlackError) {
    guard case .rateLimited(let until) = failure else { return }
    let now = clock.now()
    let end = until ?? now.addingTimeInterval(SlackWebAPI.defaultRetryAfter)
    // At least a second, so that "Retry-After: 0" cannot turn a pause into a request loop.
    retryNotBefore = min(
      max(end, now.addingTimeInterval(1)),
      now.addingTimeInterval(SlackPollPlanner.maximumRateLimitWait))
    retryNotedAt = now
  }

  private func discardTokenIfRejected(_ failure: SlackError) {
    switch failure {
    case .unauthorized, .missingToken, .keychain:
      // Whatever was shown belongs to a token that no longer works.
      token = nil
      identity = nil
      isCallHalted = true
      clearData()
    default:
      break
    }
  }

  // MARK: Mentions

  private func apply(_ found: [SlackMention]) {
    mentions = found
    if seen.timestamp == nil {
      // The first poll only draws the line: what is already there was not missed.
      seen.timestamp = clock.now().timeIntervalSince1970
      persistSeen()
    }
    recomputeUnread()
    publishAlert()
  }

  private func recomputeUnread() {
    let line = seen.timestamp ?? .infinity
    unreadCount = mentions.filter { $0.timestamp > line }.count
  }

  /// Marks everything shown as read and ends the alert.
  func markRead() {
    guard !isShutDown else { return }
    if let newest = mentions.map(\.timestamp).max(), newest > (seen.timestamp ?? 0) {
      seen.timestamp = newest
      persistSeen()
    }
    announcedUpTo = max(announcedUpTo, seen.timestamp ?? 0)
    recomputeUnread()
    endAlert()
  }

  func isUnread(_ mention: SlackMention) -> Bool {
    mention.timestamp > (seen.timestamp ?? .infinity)
  }

  func authorName(of mention: SlackMention) -> String {
    if let name = names[mention.authorID] { return name }
    return mention.authorHandle.isEmpty ? L10n.string("Someone") : mention.authorHandle
  }

  /// Looks up a few author names. Returns an error only when the token itself was rejected;
  /// anything else is a reason to stop looking up, not to fail the poll.
  private func resolveNames(token: String, generation: UInt64, epoch: UInt64) async -> SlackError? {
    var lookups = 0
    for mention in mentions {
      let author = mention.authorID
      guard !author.isEmpty, names[author] == nil, !unresolvedAuthors.contains(author) else {
        continue
      }
      guard !areNameLookupsUnavailable, lookups < Self.maximumNameLookupsPerPoll,
        isCurrentPoll(generation), tokenEpoch == epoch
      else { return nil }
      lookups += 1
      do {
        let name = try await service.displayName(token: token, userID: author)
        guard isCurrentPoll(generation), tokenEpoch == epoch else { return nil }
        if names.count >= Self.maximumCachedNames { names = [:] }
        names[author] = name
      } catch is CancellationError {
        return nil
      } catch SlackError.unauthorized {
        return .unauthorized
      } catch let error as SlackError {
        guard isCurrentPoll(generation), tokenEpoch == epoch else { return nil }
        switch error {
        case .rateLimited:
          // Honoured like any other limit: the next poll waits for it.
          noteRateLimit(error)
          return nil
        case .missingScope, .forbidden, .blockedRequest, .keychain, .missingToken:
          areNameLookupsUnavailable = true
          return nil
        case .api(let code) where code.hasPrefix("user_"):
          // The user does not exist or is not visible: asking again changes nothing.
          rememberUnresolved(author)
        default:
          // Possibly transient: the handle is shown for now. A few tries, one failure per poll,
          // then the author is left alone.
          noteLookupFailure(author)
          return nil
        }
      } catch {
        noteLookupFailure(author)
        return nil
      }
    }
    return nil
  }

  private func noteLookupFailure(_ author: String) {
    if lookupFailures.count >= Self.maximumCachedNames { lookupFailures = [:] }
    lookupFailures[author, default: 0] += 1
    if lookupFailures[author, default: 0] >= Self.maximumLookupFailures {
      rememberUnresolved(author)
    }
  }

  private func rememberUnresolved(_ author: String) {
    if unresolvedAuthors.count >= Self.maximumCachedNames { unresolvedAuthors = [] }
    unresolvedAuthors.insert(author)
  }

  private func forgetNames() {
    names = [:]
    unresolvedAuthors = []
    lookupFailures = [:]
    areNameLookupsUnavailable = false
  }

  // MARK: The alert

  private func publishAlert() {
    guard !isShutDown else { return }
    let line = seen.timestamp ?? .infinity
    let alert = SlackPollPlanner.alert(
      unreadTimestamps: mentions.map(\.timestamp).filter { $0 > line },
      announcedUpTo: announcedUpTo, alertsEnabled: configuration.mentionAlertsEnabled,
      isTabVisible: isTabVisible)
    guard let alert else { return }
    announcedUpTo = alert.newest
    isAlertShown = true
    context.publish(SlackActivityPlanner.activity(unreadCount: alert.unreadCount))
    // The only timer: armed while the alert is on screen, gone with it.
    activityTask?.cancel()
    let clock = clock
    activityTask = context.run { [weak self] in
      guard (try? await clock.sleep(SlackActivityPlanner.lifetime)) != nil else { return }
      self?.endAlert()
    }
  }

  private func endAlert() {
    activityTask?.cancel()
    activityTask = nil
    guard isAlertShown else { return }
    isAlertShown = false
    context.endActivity(key: SlackActivityPlanner.key)
  }

  private func clearData() {
    mentions = []
    unreadCount = 0
    endAlert()
  }

  // MARK: Status and presence

  func apply(_ preset: SlackStatusPreset) {
    guard let status = preset.status(now: clock.now()) else {
      notice = L10n.format(
        "“%@” has a status text or emoji Slack would not accept.", preset.name)
      return
    }
    setStatus(
      status,
      done: preset.name.isEmpty
        ? L10n.string("Status set.") : L10n.format("Status: %@.", preset.name))
  }

  func clearStatus() {
    setStatus(.cleared, done: L10n.string("Status cleared."))
  }

  private func setStatus(_ status: SlackStatus, done: String) {
    perform(
      done: done,
      { service, token in
        try await service.setStatus(token: token, status: status)
      },
      onSuccess: { [weak self] in
        // Whatever the user sets is theirs: this call neither replaces it nor clears it.
        guard let self else { return }
        isCallStatusSent = false
        if isCallOn { isCallStatusOverridden = true }
      })
  }

  func setPresence(_ presence: SlackPresence) {
    perform(
      done: presence == .away
        ? L10n.string("You appear away.") : L10n.string("Presence is automatic.")
    ) {
      service, token in
      try await service.setPresence(token: token, presence: presence)
    } onSuccess: { [weak self] in
      self?.presence = presence
    }
  }

  /// One write at a time. A request that may already have reached Slack is never cancelled to
  /// make room for another.
  /// Returns whether the request was started.
  @discardableResult
  private func perform(
    done: String,
    _ work: @escaping @Sendable (any SlackService, String) async throws -> Void,
    onSuccess: @escaping @MainActor () -> Void = {},
    onFailure: @escaping @MainActor (SlackError) -> Void = { _ in }
  ) -> Bool {
    guard !isShutDown else { return false }
    guard configuration.hasToken else {
      notice = SlackError.missingToken.description
      return false
    }
    guard !isUpdatingToken else {
      notice = L10n.string("The token is being updated. Try again in a moment.")
      return false
    }
    guard !isBusy else {
      notice = L10n.string("Another Slack request is still running. Try again in a moment.")
      return false
    }
    if let pause = pauseRemaining() {
      notice = L10n.format(
        "Slack is limiting requests. Try again at %@.",
        clock.now().addingTimeInterval(pause).formatted(date: .omitted, time: .shortened)
      )
      return false
    }
    isBusy = true
    notice = nil
    actionSerial &+= 1
    let serial = actionSerial
    let epoch = tokenEpoch
    actionTask = context.run { [weak self] in
      defer { self?.finishAction(serial) }
      do {
        guard let self, !Task.isCancelled else { return }
        let token = try await currentToken(epoch: epoch)
        try await work(service, token)
        guard !isShutDown, tokenEpoch == epoch else { return }
        notice = done
        onSuccess()
      } catch is CancellationError {
        return
      } catch PluginContextError.inactive {
        return
      } catch {
        guard let self, !isShutDown, tokenEpoch == epoch else { return }
        let failure = handleActionFailure(error)
        onFailure(failure)
      }
    }
    return true
  }
  private func finishAction(_ serial: UInt64) {
    guard actionSerial == serial else { return }
    isBusy = false
    actionTask = nil
    // A call may have started or ended while this request was in flight.
    syncCallStatus()
  }

  @discardableResult
  private func handleActionFailure(_ error: any Error) -> SlackError {
    let failure = error as? SlackError ?? .network
    notice = failure.description
    noteRateLimit(failure)
    switch failure {
    case .unauthorized, .keychain:
      discardTokenIfRejected(failure)
      isHalted = true
      isCallHalted = true
      status = .failed(failure.description)
      reconcile()
    default:
      break
    }
    return failure
  }

  // MARK: Calls

  /// Watches the call signal while the user wants their status set during calls. It is an
  /// observation, not a timer: nothing runs until the signal changes.
  private func armCallTracking() {
    callGeneration &+= 1
    hasCallRequestFailed = false
    callRateLimitStreak = 0
    callRetryTask?.cancel()
    callRetryTask = nil
    guard !isShutDown, configuration.callStatusEnabled, configuration.hasToken else {
      isCallOn = false
      isCallStatusOverridden = false
      // Switched off, or no token: a status that was set for a call is cleared if it still can be.
      syncCallStatus()
      return
    }
    let generation = callGeneration
    let inCall = withObservationTracking {
      isInCall() ?? false
    } onChange: { [weak self] in
      Task { @MainActor in self?.callSignalChanged(generation) }
    }
    if isCallOn, !inCall { isCallStatusOverridden = false }
    isCallOn = inCall
    syncCallStatus()
  }

  private func callSignalChanged(_ generation: UInt64) {
    guard !isShutDown, callGeneration == generation else { return }
    armCallTracking()
  }

  /// Brings the status on Slack in line with the call: set while a call is on, cleared when it
  /// is over. It decides from what is known now, one request at a time, and runs again whenever
  /// something changes, so a start that could not be sent (no token yet, a request in flight, a
  /// pause) is sent as soon as it can be, and a clear is never sent for a status that was not set.
  private func syncCallStatus() {
    guard !isShutDown, !isBusy, !isUpdatingToken, !isCallHalted, !hasCallRequestFailed,
      configuration.hasToken
    else { return }
    let wanted = configuration.callStatusEnabled && isCallOn && !isCallStatusOverridden
    guard wanted != isCallStatusSent else { return }
    if let pause = pauseRemaining() {
      scheduleCallRetry(after: pause + 1)
      return
    }
    if wanted {
      guard
        let preset = configuration.presets.first(where: { $0.id == configuration.callPresetID }),
        let status = preset.status(now: clock.now())
      else {
        notice = L10n.string("Choose a status for calls in Settings › Plugins.")
        hasCallRequestFailed = true
        return
      }
      sendCallStatus(status, done: L10n.string("Call status set.")) { $0.isCallStatusSent = true }
    } else {
      sendCallStatus(.cleared, done: L10n.string("Call status cleared.")) {
        $0.isCallStatusSent = false
      }
    }
  }

  private func sendCallStatus(
    _ status: SlackStatus, done: String, onSuccess: @escaping @MainActor (SlackModel) -> Void
  ) {
    perform(
      done: done,
      { service, token in
        try await service.setStatus(token: token, status: status)
      },
      onSuccess: { [weak self] in
        guard let self else { return }
        callRateLimitStreak = 0
        onSuccess(self)
      },
      onFailure: { [weak self] failure in
        guard let self else { return }
        if case .rateLimited = failure, callRateLimitStreak < Self.maximumCallRateLimits {
          // Not a failure of the request itself: it is sent again when the pause ends.
          callRateLimitStreak += 1
          if let pause = pauseRemaining() { scheduleCallRetry(after: pause + 1) }
        } else {
          hasCallRequestFailed = true
        }
      })
  }

  /// One sleeping task that ends when the pause Slack asked for does. It is not a poll: it runs
  /// once, only while a call request is waiting for the pause, and `armCallTracking` or
  /// `shutDown` cancels it.
  private func scheduleCallRetry(after delay: TimeInterval) {
    callRetryTask?.cancel()
    let generation = callGeneration
    let clock = clock
    callRetryTask = context.run { [weak self] in
      guard (try? await clock.sleep(min(delay, SlackPollPlanner.maximumRateLimitWait + 1))) != nil
      else { return }
      guard !Task.isCancelled, let self, !isShutDown, callGeneration == generation else {
        return
      }
      callRetryTask = nil
      syncCallStatus()
    }
  }

  // MARK: The token

  /// Returns whether the text was accepted for saving, so a form can keep what the user pasted
  /// when it was not.
  @discardableResult
  func saveToken(_ pasted: String) -> Bool {
    let candidate = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
    if let problem = SlackToken.problem(with: candidate) {
      notice = problem
      return false
    }
    // The same token again is the same account; any other might be another one, and then what
    // was set under the old one is not ours to clear.
    let isSameToken = token == candidate
    updateKeychain(
      notice: L10n.string("The token is saved in the Keychain."), stores: true,
      keepsCallStatus: isSameToken
    ) { keychain in
      try await keychain.setSecret(candidate, for: Self.keychainItem)
    }
    return true
  }

  func removeToken() {
    updateKeychain(
      notice: L10n.string("The token is removed."), stores: false, keepsCallStatus: false
    ) {
      keychain in
      try await keychain.removeSecret(for: Self.keychainItem)
    }
  }

  private func updateKeychain(
    notice success: String, stores: Bool, keepsCallStatus: Bool,
    _ update: @escaping @Sendable (any KeychainStore) async throws -> Void
  ) {
    guard !isShutDown else { return }
    let previous = keychainTask
    previous?.cancel()
    stopPolling()
    actionTask?.cancel()
    actionTask = nil
    isBusy = false
    tokenEpoch &+= 1
    token = nil
    identity = nil
    failures = 0
    // A pause Slack asked for outlives a changed token; only removing the token ends it.
    if !stores {
      retryNotBefore = nil
      retryNotedAt = nil
    }
    updateSerial &+= 1
    let serial = updateSerial
    isUpdatingToken = true
    keychainTask = context.run { [weak self, context, keychain] in
      await previous?.value
      let finished = await self?.writeToken(
        context: context, keychain: keychain, notice: success, stores: stores,
        keepsCallStatus: keepsCallStatus, update)
      // An older update, finished or cancelled, leaves the gate to the newer one.
      guard let self, updateSerial == serial else { return }
      isUpdatingToken = false
      // Polling resumes only now: until here no request could read the old token.
      if finished == true {
        reconcile()
        armCallTracking()
      }
    }
  }

  /// The Keychain write and its consequences. Returns whether the model should look at polling
  /// again.
  private func writeToken(
    context: PluginContext, keychain: any KeychainStore, notice success: String, stores: Bool,
    keepsCallStatus: Bool,
    _ update: @Sendable (any KeychainStore) async throws -> Void
  ) async -> Bool {
    guard !Task.isCancelled else { return false }
    do {
      _ = try await context.requestAccess(to: .keychain) {
        try await update(keychain)
        return true
      }
      guard !Task.isCancelled, !isShutDown else { return false }
      tokenEpoch &+= 1
      token = nil
      identity = nil
      if !keepsCallStatus {
        isCallStatusSent = false
        // A status chosen for the old account says nothing about the new one.
        isCallStatusOverridden = false
      }
      if !stores { isCallStatusOverridden = false }
      notice = success
      isHalted = false
      isCallHalted = false
      status = .idle
      clearData()
      // Another token may belong to another workspace: its first poll draws a new line instead
      // of judging against the old account's.
      seen = SlackSeenState()
      persistSeen()
      forgetNames()
      announcedUpTo = 0
      if !stores { lastPoll = nil }
      configuration.hasToken = stores
      return true
    } catch {
      guard !Task.isCancelled, !isShutDown else { return false }
      notice = (error as? KeychainError)?.description ?? L10n.string("The Keychain request failed.")
      return true
    }
  }

  private func currentToken(epoch: UInt64) async throws -> String {
    if let token { return token }
    var secret: String?
    do {
      _ = try await context.requestAccess(to: .keychain) { [keychain] in
        secret = try await keychain.secret(for: Self.keychainItem)
        return secret != nil
      }
    } catch is KeychainError {
      throw SlackError.keychain
    }
    try Task.checkCancellation()
    // The token may have been replaced while the Keychain was being read.
    guard !isShutDown, tokenEpoch == epoch else { throw CancellationError() }
    guard let secret, !secret.isEmpty else { throw SlackError.missingToken }
    token = secret
    return secret
  }

  private func currentIdentity(token: String, epoch: UInt64) async throws -> SlackIdentity {
    if let identity { return identity }
    let found = try await service.authenticate(token: token)
    try Task.checkCancellation()
    guard !isShutDown, tokenEpoch == epoch else { throw CancellationError() }
    identity = found
    return found
  }

  // MARK: Settings and commands

  private func configurationChanged(from old: SlackConfiguration) {
    guard configuration != old, !isShutDown else { return }
    do {
      try context.setPreference(configuration, forKey: Self.configurationKey)
    } catch PluginContextError.inactive {
      // A settings view can outlive the plugin by one update; its last write is obsolete.
    } catch {
      assertionFailure("SlackConfiguration must always be encodable: \(error)")
    }
    if configuration.presets != old.presets { publishCommands() }
    if configuration.mentionAlertsEnabled != old.mentionAlertsEnabled {
      if !configuration.mentionAlertsEnabled { endAlert() }
      reconcile()
    } else if configuration.hasToken != old.hasToken {
      reconcile()
    }
    if configuration.callStatusEnabled != old.callStatusEnabled
      || configuration.callPresetID != old.callPresetID
      || configuration.hasToken != old.hasToken
    {
      armCallTracking()
    }
  }

  private func persistSeen() {
    do {
      try context.setPreference(seen, forKey: Self.seenKey)
    } catch PluginContextError.inactive {
    } catch {
      assertionFailure("SlackSeenState must always be encodable: \(error)")
    }
  }

  private func publishCommands() {
    var commands = [
      PluginCommand(
        key: Self.refreshCommandKey, title: L10n.string("Refresh Slack Mentions"),
        keywords: ["slack", "mentions", "messages"], systemImage: "arrow.clockwise"
      ) { [weak self] in self?.refresh() },
      PluginCommand(
        key: Self.markReadCommandKey, title: L10n.string("Mark Slack Mentions Read"),
        keywords: ["slack", "unread"], systemImage: "checkmark.circle"
      ) { [weak self] in self?.markRead() },
      PluginCommand(
        key: Self.clearStatusCommandKey, title: L10n.string("Clear Slack Status"),
        keywords: ["slack", "status"], systemImage: "xmark.circle"
      ) { [weak self] in self?.clearStatus() },
    ]
    for preset in configuration.presets where !preset.name.isEmpty {
      let id = preset.id
      commands.append(
        PluginCommand(
          key: Self.presetCommandPrefix + id.uuidString,
          title: L10n.format("Slack Status: %@", preset.name),
          keywords: ["slack", "status", preset.text], systemImage: "face.smiling"
        ) { [weak self] in
          guard let self, let preset = configuration.presets.first(where: { $0.id == id }) else {
            return
          }
          apply(preset)
        })
    }
    context.setCommands(commands)
  }
}
