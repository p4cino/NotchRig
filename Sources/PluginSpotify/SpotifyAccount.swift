import Foundation
import PluginMediaCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// The user's Spotify session: the exchange of the code, the tokens and their refresh.
///
/// One actor owns the tokens, so two requests never refresh at once. Spotify may rotate the refresh
/// token, and a second refresh with the old one would end the session.
actor SpotifyAccount {
  private let transport: SpotifyTransport
  private let store: any SpotifyTokenStore
  private var tokens: SpotifyTokens?
  private var didLoad = false
  private var refreshTask: Task<SpotifyTokens, any Error>?
  /// Changes on every disconnect, so a refresh that was in flight cannot bring the tokens back.
  private var epoch = 0

  init(transport: SpotifyTransport, store: any SpotifyTokenStore) {
    self.transport = transport
    self.store = store
  }

  // MARK: Sign in and out

  /// Exchanges the code of a finished sign-in for tokens and stores them.
  func connect(
    code: String, authorization: SpotifyAuthorization, now: Date
  ) async throws {
    guard
      let request = SpotifyTransport.tokenRequest(
        fields: authorization.tokenExchangeFields(code: code))
    else { throw SpotifyError.blockedRequest }
    let startEpoch = epoch
    let (data, response) = try await transport.send(request)
    switch response.statusCode {
    case 200:
      break
    case 400, 401:
      throw SpotifyError.authorizationFailed
    case 429:
      throw SpotifyError.rateLimited(retryAfter: SpotifyTransport.retryAfter(response))
    default:
      throw SpotifyError.server(status: response.statusCode)
    }
    let fresh = try SpotifyTokenResponse.parse(
      data, clientID: authorization.clientID, previousRefreshToken: nil, now: now)
    guard startEpoch == epoch else { throw CancellationError() }
    try await store.save(fresh)
    guard startEpoch == epoch else { throw CancellationError() }
    tokens = fresh
    didLoad = true
  }

  /// Forgets the session in memory and in the Keychain.
  func disconnect() async throws {
    epoch += 1
    let pending = refreshTask
    pending?.cancel()
    _ = await pending?.result
    refreshTask = nil
    tokens = nil
    didLoad = true
    try await store.save(nil)
  }

  // MARK: Access

  /// A token that is valid at `now`, refreshed first if it is about to expire.
  ///
  /// - Parameter forceRefresh: For a token that Spotify just refused although it should be valid.
  func accessToken(
    for clientID: SpotifyClientID, now: Date, forceRefresh: Bool = false
  ) async throws -> String {
    guard let current = try await loadedTokens() else { throw SpotifyError.notConnected }
    guard current.clientID == clientID.rawValue else { throw SpotifyError.clientIDChanged }
    if !forceRefresh, !current.isExpired(at: now) { return current.accessToken }
    return try await refresh(current, clientID: clientID, now: now).accessToken
  }

  private func loadedTokens() async throws -> SpotifyTokens? {
    if !didLoad {
      let startEpoch = epoch
      // A stored session that was edited or damaged never reaches a header or a form.
      let loaded = try await store.load().flatMap { stored in
        SpotifyTokenResponse.isValid(token: stored.accessToken)
          && SpotifyTokenResponse.isValid(token: stored.refreshToken) ? stored : nil
      }
      // A disconnect or another load may have finished while the Keychain was answering.
      if !didLoad, startEpoch == epoch {
        tokens = loaded
        didLoad = true
      }
    }
    return tokens
  }

  private func refresh(
    _ current: SpotifyTokens, clientID: SpotifyClientID, now: Date
  ) async throws -> SpotifyTokens {
    if let refreshTask {
      return try await refreshTask.value
    }
    let startEpoch = epoch
    let task = Task { [self] in
      try await performRefresh(current, clientID: clientID, now: now, epoch: startEpoch)
    }
    refreshTask = task
    defer {
      if epoch == startEpoch { refreshTask = nil }
    }
    return try await task.value
  }

  private func performRefresh(
    _ current: SpotifyTokens, clientID: SpotifyClientID, now: Date, epoch startEpoch: Int
  ) async throws -> SpotifyTokens {
    guard
      let request = SpotifyTransport.tokenRequest(fields: [
        "grant_type": "refresh_token",
        "refresh_token": current.refreshToken,
        "client_id": clientID.rawValue,
      ])
    else { throw SpotifyError.blockedRequest }
    let (data, response) = try await transport.send(request)
    switch response.statusCode {
    case 200:
      break
    case 400, 401:
      // The refresh token was revoked or expired. Nothing but a new sign-in helps.
      if startEpoch == epoch {
        tokens = nil
        try? await store.save(nil)
      }
      throw SpotifyError.reauthorizationRequired
    case 429:
      throw SpotifyError.rateLimited(retryAfter: SpotifyTransport.retryAfter(response))
    default:
      throw SpotifyError.server(status: response.statusCode)
    }
    let fresh = try SpotifyTokenResponse.parse(
      data, clientID: clientID, previousRefreshToken: current.refreshToken, now: now)
    guard startEpoch == epoch else { throw CancellationError() }
    // Kept in memory even if the Keychain refuses, so the next request does not refresh again.
    tokens = fresh
    do {
      try await store.save(fresh)
    } catch {
      throw SpotifyError.keychain
    }
    return fresh
  }
}

/// The user's playback queue, from the Web API.
protocol SpotifyQueue: Sendable {
  /// The tracks that play next. Throws `SpotifyError`, or `CancellationError`.
  func upcoming(clientID: SpotifyClientID, now: Date) async throws -> [MediaTrack]
}
