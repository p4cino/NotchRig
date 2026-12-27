import Foundation

/// Minimal persistence for small preference values.
///
/// Plugins normally access preferences through ``PluginContext/preference(_:forKey:)`` and
/// ``PluginContext/setPreference(_:forKey:)``, which automatically namespace keys by plugin ID.
/// Store secrets (such as API tokens or passwords) in Keychain instead of a `KeyValueStore`.
@MainActor
public protocol KeyValueStore: AnyObject {
  /// Returns the raw bytes stored for `key`, or `nil` if absent.
  func data(forKey key: String) -> Data?
  /// Stores `data`, or removes the value when `data` is `nil`.
  func setData(_ data: Data?, forKey key: String)
}

extension KeyValueStore {
  /// Decodes a JSON-encoded value for `key`, returning `nil` when missing or no longer decodable.
  public func value<Value: Decodable>(
    _ type: Value.Type = Value.self,
    forKey key: String
  ) -> Value? {
    data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
  }

  /// JSON-encodes and stores `value` under `key`.
  public func setValue(_ value: some Encodable, forKey key: String) throws {
    setData(try JSONEncoder().encode(value), forKey: key)
  }
}
