import Foundation

/// Bounded, deduplicated, newest-first queue of notifications.
public struct NotificationQueue: Sendable {
  public static let defaultCapacity = 50
  public static let capacityRange: ClosedRange<Int> = 5...200

  private struct Entry: Sendable {
    var item: NotificationItem
    let sequence: UInt64
  }

  public private(set) var capacity: Int
  private var entries: [Entry] = []
  private var nextSequence: UInt64 = 0

  public init(capacity: Int = defaultCapacity) {
    self.capacity = max(1, capacity)
  }

  public var items: [NotificationItem] {
    entries.map(\.item)
  }

  public var count: Int {
    entries.count
  }

  public var isEmpty: Bool {
    entries.isEmpty
  }

  public var unreadCount: Int {
    entries.reduce(0) { $0 + ($1.item.isRead ? 0 : 1) }
  }

  public var newestUnread: NotificationItem? {
    entries.first { !$0.item.isRead }?.item
  }

  /// Inserts `item` if its ID is non-empty and not already present.
  /// Returns `true` if `item` is present in the queue after sorting and capacity trimming.
  @discardableResult
  public mutating func enqueue(_ item: NotificationItem) -> Bool {
    guard !item.id.isEmpty else { return false }
    guard item.receivedAt.timeIntervalSinceReferenceDate.isFinite else { return false }
    guard !entries.contains(where: { $0.item.id == item.id }) else { return false }

    entries.append(Entry(item: item, sequence: nextSequence))
    nextSequence &+= 1
    sortAndTrim()
    return entries.contains(where: { $0.item.id == item.id })
  }

  /// Updates the queue cap and evicts oldest items if needed.
  /// Returns the IDs of any evicted notifications.
  @discardableResult
  public mutating func setCapacity(_ newCapacity: Int) -> Set<String> {
    let clamped = max(1, newCapacity)
    capacity = clamped
    return trimToCapacity()
  }

  @discardableResult
  public mutating func dismiss(id: String) -> Bool {
    guard let index = entries.firstIndex(where: { $0.item.id == id }) else { return false }
    entries.remove(at: index)
    return true
  }

  public mutating func dismissAll() {
    entries.removeAll()
  }

  @discardableResult
  public mutating func markRead(id: String) -> Bool {
    guard let index = entries.firstIndex(where: { $0.item.id == id }) else { return false }
    guard !entries[index].item.isRead else { return false }
    entries[index].item.isRead = true
    return true
  }

  @discardableResult
  public mutating func markAllRead() -> Int {
    var updated = 0
    for index in entries.indices where !entries[index].item.isRead {
      entries[index].item.isRead = true
      updated += 1
    }
    return updated
  }

  private mutating func sortAndTrim() {
    entries.sort { lhs, rhs in
      if lhs.item.receivedAt != rhs.item.receivedAt {
        return lhs.item.receivedAt > rhs.item.receivedAt
      }
      return lhs.sequence > rhs.sequence
    }
    trimToCapacity()
  }

  @discardableResult
  private mutating func trimToCapacity() -> Set<String> {
    guard entries.count > capacity else { return [] }
    let evicted = Set(entries[capacity...].map(\.item.id))
    entries.removeSubrange(capacity...)
    return evicted
  }
}
