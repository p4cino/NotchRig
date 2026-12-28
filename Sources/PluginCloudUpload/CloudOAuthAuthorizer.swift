import Foundation
import PluginKeychain

/// What an upload sends in its `Authorization: Bearer` header.
enum CloudUploadCredential: Sendable, Equatable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  /// Pasted by hand; never refreshed.
  case manual(String)
  /// From the OAuth flow; refreshed shortly before expiry and once after a 401.
  case oauth(CloudOAuthTokenSet)

  var accessToken: String {
    switch self {
    case .manual(let token): token
    case .oauth(let tokens): tokens.accessToken
    }
  }

  var description: String { "CloudUploadCredential(<redacted>)" }
  var debugDescription: String { description }
}

/// Keychain access and refresh decisions for OAuth connections. Holds no state of its own.
struct CloudOAuthAuthorizer: Sendable {
  let keychain: any KeychainStore
  let client: CloudOAuthClient

  // MARK: Keychain

  func loadTokens(for provider: CloudProviderID) async throws -> CloudOAuthTokenSet? {
    guard
      let json = try await keychainCall({
        try await keychain.secret(for: provider.oauthTokenSetItem)
      })
    else { return nil }
    // An unreadable item is an error, not "not connected", so it is never silently replaced.
    guard let tokens = try? JSONDecoder().decode(CloudOAuthTokenSet.self, from: Data(json.utf8))
    else { throw CloudUploadError.keychain }
    return tokens
  }

  func saveTokens(_ tokens: CloudOAuthTokenSet, for provider: CloudProviderID) async throws {
    guard let data = try? JSONEncoder().encode(tokens) else { throw CloudUploadError.keychain }
    let json = String(decoding: data, as: UTF8.self)
    try await keychainCall { try await keychain.setSecret(json, for: provider.oauthTokenSetItem) }
  }

  func loadClientSecret(for provider: CloudProviderID) async throws -> String? {
    guard provider.acceptsOAuthClientSecret else { return nil }
    return try await keychainCall {
      try await keychain.secret(for: provider.oauthClientSecretItem)
    }
  }

  func saveClientSecret(_ secret: String, for provider: CloudProviderID) async throws {
    try await keychainCall {
      try await keychain.setSecret(secret, for: provider.oauthClientSecretItem)
    }
  }

  /// Deletes the OAuth tokens of `provider`. The client secret and the manual token stay.
  func removeTokens(for provider: CloudProviderID) async throws {
    try await keychainCall { try await keychain.removeSecret(for: provider.oauthTokenSetItem) }
  }

  /// Deletes the OAuth tokens and the client secret of `provider`. The manual token stays.
  func removeAll(for provider: CloudProviderID) async throws {
    try await removeTokens(for: provider)
    try await keychainCall { try await keychain.removeSecret(for: provider.oauthClientSecretItem) }
  }

  // MARK: Credentials

  /// The credential for the next request: OAuth tokens (refreshed when close to expiry) if the
  /// provider is connected, otherwise the manually pasted token. `nil` when there is neither.
  func credential(
    for provider: CloudProviderID,
    clientID: String?,
    isOAuthConnected: Bool,
    now: Date
  ) async throws -> CloudUploadCredential? {
    if isOAuthConnected, let tokens = try await loadTokens(for: provider) {
      switch CloudOAuthRefreshPolicy.decision(for: tokens, now: now) {
      case .useAsIs:
        return .oauth(tokens)
      case .reconnect:
        throw CloudUploadError.oauthReconnectRequired(provider)
      case .refresh:
        return .oauth(try await refresh(tokens, provider: provider, clientID: clientID, now: now))
      }
    }
    guard
      let manual = try await keychainCall({ try await keychain.secret(for: provider.keychainItem) }
      ),
      let validated = CloudUploadTokenValidator.validate(manual)
    else { return nil }
    return .manual(validated)
  }

  /// Refreshes `tokens` and writes the new set to the Keychain.
  func refresh(
    _ tokens: CloudOAuthTokenSet,
    provider: CloudProviderID,
    clientID: String?,
    now: Date
  ) async throws -> CloudOAuthTokenSet {
    guard let clientID = clientID.flatMap(CloudOAuthClientIDValidator.validate) else {
      throw CloudUploadError.oauthClientIDMissing(provider)
    }
    let secret = try await loadClientSecret(for: provider)
    let refreshed = try await client.refresh(
      provider: provider, clientID: clientID, clientSecret: secret, tokens: tokens, now: now)
    // A disconnect that raced this refresh must not be undone by writing the tokens back.
    try Task.checkCancellation()
    try await saveTokens(refreshed, for: provider)
    return refreshed
  }

  private func keychainCall<T: Sendable>(
    _ operation: () async throws -> T
  ) async throws -> T {
    do {
      return try await operation()
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      throw CloudUploadError.keychain
    }
  }
}
