import Foundation

/// Pure value-type store implementing deduplication, retention, pinning, and search.
struct ClipboardHistoryStore: Equatable, Sendable {
  struct Mutation: Equatable, Sendable {
    var activeItem: ClipboardItem?
    var removedIDs: [UUID]
    var didChange: Bool
  }

  private(set) var items: [ClipboardItem]

  init(items: [ClipboardItem] = []) {
    self.items = items
  }

  mutating func record(
    _ item: ClipboardItem,
    maxCount: Int,
    retentionHours: Int,
    now: Date
  ) -> Mutation {
    let previous = items
    let candidate: ClipboardItem

    if let existingIndex = items.firstIndex(where: { $0.contentHash == item.contentHash }) {
      let existing = items.remove(at: existingIndex)
      let mergedContent: ClipboardContent
      switch (existing.content, item.content) {
      case (.image(var existingInfo), .image(let incomingInfo)):
        existingInfo.ocrText = existingInfo.ocrText ?? incomingInfo.ocrText
        mergedContent = .image(existingInfo)
      default:
        mergedContent = existing.content
      }
      candidate = ClipboardItem(
        id: existing.id,
        content: mergedContent,
        contentHash: existing.contentHash,
        capturedAt: now,
        isPinned: existing.isPinned,
        sourceAppBundleID: existing.sourceAppBundleID ?? item.sourceAppBundleID
      )
    } else {
      var fresh = item
      fresh.capturedAt = now
      candidate = fresh
    }

    items.insert(candidate, at: 0)
    let removedIDs = enforceLimits(maxCount: maxCount, retentionHours: retentionHours, now: now)
    let activeItem = items.first { $0.id == candidate.id }
    return Mutation(
      activeItem: activeItem,
      removedIDs: removedIDs,
      didChange: items != previous
    )
  }

  mutating func togglePin(id: UUID, now: Date) -> Bool {
    guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
    items[index].isPinned.toggle()
    if !items[index].isPinned {
      // Refresh timestamp when unpinning so a long-pinned entry doesn't immediately expire.
      items[index].capturedAt = now
    }
    return true
  }

  mutating func delete(id: UUID) -> Bool {
    guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
    items.remove(at: index)
    return true
  }

  mutating func setOCRText(_ text: String, for id: UUID) -> Bool {
    guard let index = items.firstIndex(where: { $0.id == id }),
      case .image(var info) = items[index].content
    else {
      return false
    }
    info.ocrText = text
    items[index].content = .image(info)
    return true
  }

  mutating func promote(id: UUID, at now: Date) -> Bool {
    guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
    var item = items.remove(at: index)
    item.capturedAt = now
    items.insert(item, at: 0)
    return true
  }

  mutating func enforceLimits(maxCount: Int, retentionHours: Int, now: Date) -> [UUID] {
    var removedIDs: [UUID] = []

    if retentionHours > 0 {
      let cutoff = now.addingTimeInterval(-TimeInterval(retentionHours) * 3600)
      var retained: [ClipboardItem] = []
      retained.reserveCapacity(items.count)
      for item in items {
        if !item.isPinned && item.capturedAt < cutoff {
          removedIDs.append(item.id)
        } else {
          retained.append(item)
        }
      }
      items = retained
    }

    let limit = max(0, maxCount)
    while items.count > limit {
      guard let oldestUnpinnedIndex = items.lastIndex(where: { !$0.isPinned }) else {
        break
      }
      removedIDs.append(items[oldestUnpinnedIndex].id)
      items.remove(at: oldestUnpinnedIndex)
    }

    return removedIDs
  }

  mutating func clearAll() -> [UUID] {
    let removedIDs = items.map(\.id)
    items.removeAll()
    return removedIDs
  }

  func filtered(by filter: ClipboardFilter, query: String) -> [ClipboardItem] {
    let normalizedQuery = Self.normalizeForSearch(
      query.trimmingCharacters(in: .whitespacesAndNewlines)
    )
    return items.filter { item in
      let matchesFilter =
        switch filter {
        case .all:
          true
        case .text:
          if case .text = item.content { true } else { false }
        case .links:
          item.isLink
        case .images:
          item.isImage
        case .pinned:
          item.isPinned
        }
      guard matchesFilter else { return false }
      guard !normalizedQuery.isEmpty else { return true }
      return Self.normalizeForSearch(item.searchableText).contains(normalizedQuery)
    }
  }

  /// Folds case, diacritics, and Polish stroked L (`ł`/`Ł`), which Foundation leaves untouched.
  private static func normalizeForSearch(_ text: String) -> String {
    text
      .replacingOccurrences(of: "ł", with: "l")
      .replacingOccurrences(of: "Ł", with: "l")
      .folding(
        options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pl"))
  }
}
