#if os(macOS)
  import OAuthLoopback

  typealias NetworkSpotifyCallbackSession = NetworkOAuthLoopbackSession

  /// The shared `127.0.0.1` listener, reporting `SpotifyError.listenerUnavailable` when it fails.
  struct NetworkSpotifyCallbackListener: SpotifyCallbackListener {
    func open() async throws -> any SpotifyCallbackSession {
      try await NetworkOAuthLoopbackListener(unavailable: SpotifyError.listenerUnavailable).open()
    }
  }
#endif
