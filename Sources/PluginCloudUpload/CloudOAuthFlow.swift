import Foundation

// The interactive sign-in: open a loopback listener, open the browser, wait for exactly one
// matching redirect, exchange the code. The listener, the browser and the clock are injected, so
// the whole flow runs in unit tests without a socket, a browser or a sleep.

/// One bound loopback listener. It accepts requests until one carries the expected `state`, answers
/// it, closes, and never accepts another.
@MainActor
protocol CloudOAuthRedirectSession: AnyObject, Sendable {
  /// The ephemeral port on `127.0.0.1`.
  var port: UInt16 { get }
  /// Returns only a callback whose `state` matched the one the session was opened with, and only
  /// once. Throws `CancellationError` once `close()` ran or the awaiting task was cancelled.
  /// Requests with another `state` get an error page and are ignored.
  func awaitCallback() async throws -> CloudOAuthCallback
  /// Synchronous and idempotent: releases the socket and ends a pending `awaitCallback`.
  func close()
}

@MainActor
protocol CloudOAuthRedirectListening: AnyObject {
  /// Binds `127.0.0.1` on an ephemeral port. Never `0.0.0.0`, never IPv6. Only a request that
  /// carries `expectedState` is accepted.
  func open(expectedState: String) async throws -> any CloudOAuthRedirectSession
}

@MainActor
protocol CloudOAuthBrowserOpening: AnyObject {
  /// Opens `url` in the default browser; `false` when the system refused.
  func open(_ url: URL) -> Bool
}

@MainActor
final class CloudOAuthFlow {
  typealias Sleeper = @Sendable (Duration) async throws -> Void

  private let client: CloudOAuthClient
  private let listener: any CloudOAuthRedirectListening
  private let browser: any CloudOAuthBrowserOpening
  private let random: any CloudOAuthRandomSource
  private let sleep: Sleeper
  private let timeout: Duration
  private var activeSession: (any CloudOAuthRedirectSession)?
  private var didTimeOut = false
  private var isOpening = false

  init(
    client: CloudOAuthClient,
    listener: any CloudOAuthRedirectListening,
    browser: any CloudOAuthBrowserOpening,
    random: any CloudOAuthRandomSource,
    sleep: @escaping Sleeper,
    timeout: Duration = CloudUploadConstants.oauthSignInTimeout
  ) {
    self.client = client
    self.listener = listener
    self.browser = browser
    self.random = random
    self.sleep = sleep
    self.timeout = timeout
  }

  var isRunning: Bool { activeSession != nil || isOpening }

  /// Closes the listener now. A pending `connect` then ends with `CancellationError`.
  func cancelActive() {
    activeSession?.close()
    activeSession = nil
  }

  func connect(
    provider: CloudProviderID,
    clientID rawClientID: String,
    clientSecret: String?,
    now: @MainActor () -> Date
  ) async throws -> CloudOAuthTokenSet {
    guard let clientID = CloudOAuthClientIDValidator.validate(rawClientID) else {
      throw CloudUploadError.oauthInvalidClientID
    }
    guard !isRunning else { throw CloudUploadError.oauthBusy }
    isOpening = true
    defer { isOpening = false }

    let state = CloudOAuthPKCE.makeState(random: random)
    let session: any CloudOAuthRedirectSession
    do {
      session = try await listener.open(expectedState: state)
    } catch is CancellationError {
      throw CloudUploadError.cancelled
    } catch {
      throw CloudUploadError.oauthListenerFailed
    }
    activeSession = session
    defer {
      session.close()
      if activeSession === session { activeSession = nil }
    }
    guard !Task.isCancelled else { throw CloudUploadError.cancelled }

    let pkce = CloudOAuthPKCE(random: random)
    let redirectURI = CloudOAuthRequests.redirectURI(port: session.port)
    guard
      let authorizationURL = CloudOAuthRequests.authorizationURL(
        provider: provider, clientID: clientID, redirectURI: redirectURI, state: state,
        codeChallenge: pkce.challenge)
    else { throw CloudUploadError.blockedRequest }

    guard browser.open(authorizationURL) else { throw CloudUploadError.oauthBrowserFailed }

    let callback = try await waitForCallback(session: session)
    guard case .code(let code) = callback else { throw CloudUploadError.oauthDenied }

    // The browser tab is done; stop listening before the token request goes out.
    session.close()
    do {
      return try await client.exchangeCode(
        provider: provider, clientID: clientID, clientSecret: clientSecret, code: code,
        verifier: pkce.verifier, redirectURI: redirectURI, now: now())
    } catch is CancellationError {
      throw CloudUploadError.cancelled
    }
  }

  /// Waits for the redirect. A timer closes the session when the time is up, which ends the wait.
  private func waitForCallback(
    session: any CloudOAuthRedirectSession
  ) async throws -> CloudOAuthCallback {
    let sleep = self.sleep
    let timeout = self.timeout
    didTimeOut = false
    let timer = Task { @MainActor [weak self] in
      do { try await sleep(timeout) } catch { return }
      self?.didTimeOut = true
      session.close()
    }
    defer { timer.cancel() }
    do {
      return try await session.awaitCallback()
    } catch is CancellationError {
      throw didTimeOut ? CloudUploadError.oauthTimedOut : CloudUploadError.cancelled
    }
  }
}

/// Used where no real listener exists (non-macOS builds, tests that never connect).
@MainActor
final class CloudOAuthUnavailableListener: CloudOAuthRedirectListening {
  func open(expectedState: String) async throws -> any CloudOAuthRedirectSession {
    throw CloudUploadError.oauthListenerFailed
  }
}

@MainActor
final class CloudOAuthUnavailableBrowser: CloudOAuthBrowserOpening {
  func open(_ url: URL) -> Bool { false }
}
