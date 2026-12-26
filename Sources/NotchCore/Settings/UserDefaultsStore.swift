import Foundation
import NotchPluginSDK

/// Stores preferences in `UserDefaults`.
@MainActor
public final class UserDefaultsStore: KeyValueStore {
  private let defaults: UserDefaults

  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  public func data(forKey key: String) -> Data? {
    defaults.data(forKey: key)
  }

  public func setData(_ data: Data?, forKey key: String) {
    if let data {
      defaults.set(data, forKey: key)
    } else {
      defaults.removeObject(forKey: key)
    }
  }
}
