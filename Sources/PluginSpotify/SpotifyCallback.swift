import OAuthLoopback

// The loopback redirect (listener, request reader, answer page) is shared with the other plugins
// that sign in through the browser: see `Sources/OAuthLoopback`. Redirect URI for the user to
// register: `http://127.0.0.1/callback`, Spotify accepts any port there for PKCE (RFC 8252, 7.3).
typealias SpotifyCallbackListener = OAuthLoopbackListening
typealias SpotifyCallbackSession = OAuthLoopbackSession
typealias SpotifyCallbackRequest = OAuthLoopbackRequest
