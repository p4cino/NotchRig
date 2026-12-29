import Foundation
import NotchPluginSDK

@MainActor
public final class InMemoryStore: KeyValueStore {
  public private(set) var storage: [String: Data] = [:]

  public init() {}

  public func data(forKey key: String) -> Data? {
    storage[key]
  }

  public func setData(_ data: Data?, forKey key: String) {
    storage[key] = data
  }
}
