import Foundation
import NotchPluginSDK
import Observation

/// Persists update channel preferences using the core's key-value store.
@Observable
@MainActor
public final class UpdatePreferences {
  public static let storageKey = "updates.preferences"

  public var channel: UpdateChannel {
    didSet {
      if channel != oldValue {
        persist()
      }
    }
  }

  public var allowedSparkleChannels: Set<String> {
    channel.sparkleAllowedChannels
  }

  @ObservationIgnored private let store: any KeyValueStore

  public init(store: any KeyValueStore) {
    self.store = store
    let stored = store.value(StoredValues.self, forKey: Self.storageKey)
    channel = stored?.channel ?? .stable
  }

  public convenience init(defaults: UserDefaults = .standard) {
    self.init(store: UserDefaultsStore(defaults: defaults))
  }

  private func persist() {
    do {
      try store.setValue(StoredValues(channel: channel), forKey: Self.storageKey)
    } catch {
      assertionFailure("UpdatePreferences must always be encodable: \(error)")
    }
  }

  private struct StoredValues: Codable {
    var channel: UpdateChannel

    init(channel: UpdateChannel = .stable) {
      self.channel = channel
    }

    init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      channel = (try? container.decodeIfPresent(UpdateChannel.self, forKey: .channel)) ?? .stable
    }
  }
}
