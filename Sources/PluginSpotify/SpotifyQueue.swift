import Foundation
import PluginMediaCore

struct SpotifyTokens: Hashable, Codable, Sendable {
  let accessToken: String
  let refreshToken: String
  let expiresAt: Date

  /// Treats a token that is about to expire as expired, so it does not lapse in transit.
  func isExpired(at now: Date) -> Bool {
    now.addingTimeInterval(60) >= expiresAt
  }
}

extension SpotifyTokens: CustomStringConvertible, CustomDebugStringConvertible {
  var description: String {
    "SpotifyTokens(expiresAt: \(expiresAt), accessToken: <redacted>, refreshToken: <redacted>)"
  }

  var debugDescription: String { description }
}

/// Stores the user's tokens. The app must implement it with the Keychain; tests use memory.
protocol SpotifyTokenStore: Sendable {
  func load() async throws -> SpotifyTokens?
  /// Stores `tokens`, or removes them when `tokens` is `nil`.
  func save(_ tokens: SpotifyTokens?) async throws
}

/// The playback queue, which AppleScript does not offer. Backed by the Spotify Web API.
protocol SpotifyQueue: Sendable {
  func upcoming() async throws -> [MediaTrack]
  /// Adds a track by its Spotify URI.
  func add(_ uri: String) async throws
}
