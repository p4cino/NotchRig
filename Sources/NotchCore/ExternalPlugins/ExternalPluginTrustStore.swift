import Foundation
import NotchPluginSDK
import Observation

/// Persists explicit user trust decisions for external plugins, pinned to each executable's
/// SHA-256 digest.
///
/// Every external plugin is untrusted and disabled by default. If an approved executable's digest
/// changes on disk, trust is automatically invalidated and `isEnabled` is persisted as `false`
/// until the user explicitly re-approves the new binary.
@Observable
@MainActor
public final class ExternalPluginTrustStore {
  public static let storageKey = "externalPlugins.trustRecords"

  public struct TrustRecord: Codable, Equatable, Sendable {
    public let executableSHA256: String
    public let approvedAt: Date
    public var isEnabled: Bool

    public init(executableSHA256: String, approvedAt: Date, isEnabled: Bool) {
      self.executableSHA256 = executableSHA256.lowercased()
      self.approvedAt = approvedAt
      self.isEnabled = isEnabled
    }
  }

  public enum TrustStatus: Equatable, Sendable {
    case untrusted
    case trusted(TrustRecord)
    case trustInvalidated(previousSHA256: String, currentSHA256: String)
  }

  public private(set) var records: [String: TrustRecord]

  @ObservationIgnored private let store: any KeyValueStore
  @ObservationIgnored private let now: @Sendable () -> Date

  public init(
    store: any KeyValueStore,
    now: @escaping @Sendable () -> Date = Date.init
  ) {
    self.store = store
    self.now = now
    self.records = store.value([String: TrustRecord].self, forKey: Self.storageKey) ?? [:]
  }

  public func status(for pluginID: PluginID, executableSHA256: String) -> TrustStatus {
    let normalized = executableSHA256.lowercased()
    guard let record = records[pluginID.rawValue] else {
      return .untrusted
    }
    guard record.executableSHA256.lowercased() == normalized else {
      return .trustInvalidated(
        previousSHA256: record.executableSHA256,
        currentSHA256: normalized
      )
    }
    return .trusted(record)
  }

  public func isTrustedAndEnabled(for pluginID: PluginID, executableSHA256: String) -> Bool {
    guard case .trusted(let record) = status(for: pluginID, executableSHA256: executableSHA256)
    else {
      return false
    }
    return record.isEnabled
  }

  /// Records explicit user approval for `pluginID` at the given executable digest and enables it.
  public func trustAndEnable(pluginID: PluginID, executableSHA256: String, at date: Date? = nil) {
    records[pluginID.rawValue] = TrustRecord(
      executableSHA256: executableSHA256.lowercased(),
      approvedAt: date ?? now(),
      isEnabled: true
    )
    persist()
  }

  /// Updates the enabled flag only when `pluginID` is currently trusted for `currentSHA256`.
  ///
  /// Returns `false` (and leaves the plugin disabled) if untrusted or if the digest does not match.
  @discardableResult
  public func setEnabled(_ isEnabled: Bool, for pluginID: PluginID, currentSHA256: String) -> Bool {
    guard case .trusted(var record) = status(for: pluginID, executableSHA256: currentSHA256) else {
      if !isEnabled, var existing = records[pluginID.rawValue], existing.isEnabled {
        existing.isEnabled = false
        records[pluginID.rawValue] = existing
        persist()
      }
      return false
    }
    record.isEnabled = isEnabled
    records[pluginID.rawValue] = record
    persist()
    return true
  }

  /// Removes any trust approval for `pluginID`, returning it to `.untrusted`.
  public func revoke(for pluginID: PluginID) {
    guard records.removeValue(forKey: pluginID.rawValue) != nil else { return }
    persist()
  }

  /// Verifies stored trust records against the currently discovered binaries. Any plugin whose
  /// executable digest no longer matches its approved record is forced disabled and persisted so
  /// it cannot execute again without explicit re-approval (even if the old binary returns).
  @discardableResult
  public func verifyAndInvalidateStaleTrust(against discovered: [DiscoveredExternalPlugin])
    -> [PluginID]
  {
    var invalidated: [PluginID] = []
    var didChange = false
    for plugin in discovered {
      let key = plugin.id.rawValue
      guard var record = records[key] else { continue }
      if record.executableSHA256.lowercased() != plugin.executableSHA256.lowercased() {
        invalidated.append(plugin.id)
        if record.isEnabled {
          record.isEnabled = false
          records[key] = record
          didChange = true
        }
      }
    }
    if didChange {
      persist()
    }
    return invalidated
  }

  private func persist() {
    try? store.setValue(records, forKey: Self.storageKey)
  }
}
