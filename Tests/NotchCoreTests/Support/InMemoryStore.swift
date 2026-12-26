import Foundation
import NotchPluginSDK

@MainActor
final class InMemoryStore: KeyValueStore {
  private(set) var storage: [String: Data] = [:]

  func data(forKey key: String) -> Data? {
    storage[key]
  }

  func setData(_ data: Data?, forKey key: String) {
    storage[key] = data
  }
}
