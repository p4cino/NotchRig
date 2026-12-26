import Foundation

/// Minimal persistence for small preference values.
@MainActor
public protocol KeyValueStore: AnyObject {
  func data(forKey key: String) -> Data?
  /// Stores `data`, or removes the value when `data` is `nil`.
  func setData(_ data: Data?, forKey key: String)
}

extension KeyValueStore {
  /// Returns `nil` when the value is missing or no longer decodable.
  public func value<Value: Decodable>(
    _ type: Value.Type = Value.self,
    forKey key: String
  ) -> Value? {
    data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
  }

  public func setValue(_ value: some Encodable, forKey key: String) throws {
    setData(try JSONEncoder().encode(value), forKey: key)
  }
}
