import Foundation
import PluginKeychain

/// Everything the queue feature needs from outside, so tests replace all of it.
struct SpotifyServices: Sendable {
  var http: any SpotifyHTTPClient
  var keychain: any KeychainStore
  var listener: any SpotifyCallbackListener
  var random: any SpotifyRandomSource
  var sha256: @Sendable (Data) -> Data
  /// Opens the authorization page in the user's browser. `false` when it could not be opened.
  var openURL: @MainActor @Sendable (URL) -> Bool
}
