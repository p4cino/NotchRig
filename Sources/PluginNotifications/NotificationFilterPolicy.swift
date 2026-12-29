import Foundation

/// Controls which application bundle IDs are allowed into the notification queue.
public enum NotificationFilterMode: String, CaseIterable, Codable, Sendable {
  case all
  case allowList
  case denyList

  public var displayName: String {
    switch self {
    case .all: L10n.string("All apps")
    case .allowList: L10n.string("Allow list")
    case .denyList: L10n.string("Deny list")
    }
  }
}

/// Per-app allow/deny filter persisted via `KeyValueStore`.
public struct NotificationFilterPolicy: Hashable, Codable, Sendable {
  public var mode: NotificationFilterMode
  public var allowList: Set<String> {
    didSet {
      let normalized = Self.normalize(allowList)
      if allowList != normalized {
        allowList = normalized
      }
    }
  }
  public var denyList: Set<String> {
    didSet {
      let normalized = Self.normalize(denyList)
      if denyList != normalized {
        denyList = normalized
      }
    }
  }

  public init(
    mode: NotificationFilterMode = .all,
    allowList: Set<String> = [],
    denyList: Set<String> = []
  ) {
    self.mode = mode
    self.allowList = Self.normalize(allowList)
    self.denyList = Self.normalize(denyList)
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let mode = try container.decodeIfPresent(NotificationFilterMode.self, forKey: .mode) ?? .all
    let allow = try container.decodeIfPresent([String].self, forKey: .allowList) ?? []
    let deny = try container.decodeIfPresent([String].self, forKey: .denyList) ?? []
    self.init(mode: mode, allowList: Set(allow), denyList: Set(deny))
  }

  public func allows(bundleID: String) -> Bool {
    let normalized = Self.normalizeBundleID(bundleID)
    switch mode {
    case .all:
      return true
    case .allowList:
      guard let normalized else { return false }
      return allowList.contains(normalized)
    case .denyList:
      guard let normalized else { return true }
      return !denyList.contains(normalized)
    }
  }

  public func allows(_ item: NotificationItem) -> Bool {
    allows(bundleID: item.bundleID)
  }

  @discardableResult
  public mutating func addBundleID(_ raw: String, to list: NotificationFilterMode) -> Bool {
    guard let normalized = Self.normalizeBundleID(raw) else { return false }
    switch list {
    case .allowList:
      return allowList.insert(normalized).inserted
    case .denyList:
      return denyList.insert(normalized).inserted
    case .all:
      return false
    }
  }

  public mutating func removeBundleID(_ raw: String, from list: NotificationFilterMode) {
    guard let normalized = Self.normalizeBundleID(raw) else { return }
    switch list {
    case .allowList:
      allowList.remove(normalized)
    case .denyList:
      denyList.remove(normalized)
    case .all:
      break
    }
  }

  public nonisolated static func normalizeBundleID(_ raw: String) -> String? {
    let normalized = NotificationItem.normalizeBundleID(raw)
    return normalized.isEmpty ? nil : normalized
  }

  public nonisolated static func normalize(_ rawIDs: some Sequence<String>) -> Set<String> {
    Set(rawIDs.compactMap(normalizeBundleID))
  }
}
