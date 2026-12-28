import Foundation
import NotchPluginSDK
import PluginKeychain

/// The session of one Client ID. Lives only in the Keychain and in memory.
struct SpotifyTokens: Hashable, Codable, Sendable {
  /// The Client ID the tokens were issued to. A refresh with another one would fail.
  let clientID: String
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

/// Stores the user's tokens. The app implements it with the Keychain; tests use memory.
protocol SpotifyTokenStore: Sendable {
  /// `nil` when nothing is stored or what is stored is not a session of this version.
  func load() async throws -> SpotifyTokens?
  /// Stores `tokens`, or removes them when `tokens` is `nil`.
  func save(_ tokens: SpotifyTokens?) async throws
}

/// Keeps the tokens as one JSON secret in the Keychain, behind the plugin's Keychain permission.
struct KeychainSpotifyTokenStore: SpotifyTokenStore {
  static let item = KeychainItem(service: "dev.notchhub.spotify", account: "oauth-session")

  private let keychain: any KeychainStore
  private let context: PluginContext

  init(keychain: any KeychainStore, context: PluginContext) {
    self.keychain = keychain
    self.context = context
  }

  func load() async throws -> SpotifyTokens? {
    let secret: String? = try await gated { keychain in
      try await keychain.secret(for: Self.item)
    }
    guard let secret else { return nil }
    return try? JSONDecoder().decode(SpotifyTokens.self, from: Data(secret.utf8))
  }

  func save(_ tokens: SpotifyTokens?) async throws {
    if let tokens {
      let data = try JSONEncoder().encode(tokens)
      guard let secret = String(data: data, encoding: .utf8) else { throw SpotifyError.keychain }
      try await gated { keychain in
        try await keychain.setSecret(secret, for: Self.item)
      }
    } else {
      try await gated { keychain in
        try await keychain.removeSecret(for: Self.item)
      }
    }
  }

  /// Runs `operation` only while the plugin is enabled. Failures never carry the Keychain's text.
  private func gated<Result: Sendable>(
    _ operation: @escaping @Sendable (any KeychainStore) async throws -> Result
  ) async throws -> Result {
    let keychain = self.keychain
    let box = ResultBox<Result>()
    do {
      let granted = try await context.requestAccess(to: .keychain) {
        await box.set(try await operation(keychain))
        return true
      }
      guard granted, let result = await box.value else { throw SpotifyError.keychain }
      return result
    } catch PluginContextError.inactive {
      throw CancellationError()
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      throw SpotifyError.keychain
    }
  }
}

/// Carries the Keychain's answer out of the permission closure, which can only return a flag.
private actor ResultBox<Value: Sendable> {
  private(set) var value: Value?

  func set(_ value: Value) {
    self.value = value
  }
}
