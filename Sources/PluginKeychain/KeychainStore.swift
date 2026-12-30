/// Identifies one secret. Neither part is secret itself.
public struct KeychainItem: Hashable, Sendable {
  /// Reverse-DNS name of the feature, for example `dev.notchrig.jira`.
  public let service: String
  public let account: String

  public init(service: String, account: String) {
    self.service = service
    self.account = account
  }
}

public enum KeychainError: Error, CustomStringConvertible, Hashable, Sendable {
  /// The stored data is not UTF-8 text.
  case unreadableItem
  /// An `OSStatus` from Security.framework.
  case system(status: Int32)

  public var description: String {
    switch self {
    case .unreadableItem: "The Keychain item could not be read."
    case .system(let status): "The Keychain reported error \(status)."
    }
  }
}

/// Stores secrets. The methods are asynchronous because macOS may ask the user for permission.
public protocol KeychainStore: Sendable {
  /// Returns `nil` when the item does not exist.
  func secret(for item: KeychainItem) async throws -> String?
  /// Creates the item or replaces its secret.
  func setSecret(_ secret: String, for item: KeychainItem) async throws
  /// Succeeds when the item does not exist.
  func removeSecret(for item: KeychainItem) async throws
}
