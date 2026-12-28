import Foundation

/// Deterministic result caps applied during launcher ranking.
public struct LauncherRankingLimits: Equatable, Sendable {
  public var maxTotal: Int
  public var perKind: [LauncherItemKind: Int]

  public static let `default` = LauncherRankingLimits(
    maxTotal: 30,
    perKind: [
      .app: 12,
      .snippet: 8,
      .systemSetting: 8,
      .file: 12,
    ]
  )

  public init(maxTotal: Int, perKind: [LauncherItemKind: Int]) {
    self.maxTotal = max(0, maxTotal)
    self.perKind = perKind
  }

  func cap(for kind: LauncherItemKind) -> Int {
    max(0, perKind[kind] ?? maxTotal)
  }
}

/// Pure-Swift ranking engine: case-, diacritic-, and Polish `ł`-insensitive with deterministic caps.
public enum LauncherRanking {
  public static func rank(
    items: [LauncherItem],
    query: String,
    limits: LauncherRankingLimits = .default
  ) -> [LauncherItem] {
    guard limits.maxTotal > 0 else { return [] }
    let deduplicated = deduplicate(items)
    let terms = LauncherText.queryTerms(query)
    if terms.isEmpty {
      return curatedEmptyQuery(from: deduplicated, limits: limits)
    }

    let fullQuery = LauncherText.fold(LauncherText.query(query))
    var scored: [(item: LauncherItem, score: Int, foldedTitle: String)] = []
    scored.reserveCapacity(deduplicated.count)
    for item in deduplicated {
      guard let score = score(item: item, fullQuery: fullQuery, terms: terms) else { continue }
      scored.append((item, score, LauncherText.fold(item.title)))
    }

    scored.sort { lhs, rhs in
      if lhs.score != rhs.score { return lhs.score > rhs.score }
      if lhs.item.kind.rankOrder != rhs.item.kind.rankOrder {
        return lhs.item.kind.rankOrder < rhs.item.kind.rankOrder
      }
      if lhs.foldedTitle.count != rhs.foldedTitle.count {
        return lhs.foldedTitle.count < rhs.foldedTitle.count
      }
      if lhs.foldedTitle != rhs.foldedTitle {
        return lhs.foldedTitle < rhs.foldedTitle
      }
      return lhs.item.id < rhs.item.id
    }

    return applyCaps(to: scored.map(\.item), limits: limits)
  }

  /// Empty query omits file results and shows curated apps, snippets, and settings.
  private static func curatedEmptyQuery(
    from items: [LauncherItem],
    limits: LauncherRankingLimits
  ) -> [LauncherItem] {
    let grouped = Dictionary(grouping: items.filter { $0.kind != .file }, by: \.kind)
    var ordered: [LauncherItem] = []
    for kind in [LauncherItemKind.app, .snippet, .systemSetting] {
      let rawBucket = grouped[kind] ?? []
      if kind == .snippet {
        // Snippets already arrive sorted most-recently-updated first from the library.
        ordered.append(contentsOf: rawBucket.prefix(limits.cap(for: kind)))
        continue
      }
      let sorted = rawBucket.sorted { lhs, rhs in
        let left = LauncherText.fold(lhs.title)
        let right = LauncherText.fold(rhs.title)
        return left == right ? lhs.id < rhs.id : left < right
      }
      ordered.append(contentsOf: sorted.prefix(limits.cap(for: kind)))
    }
    return Array(ordered.prefix(limits.maxTotal))
  }

  private static func applyCaps(
    to items: [LauncherItem],
    limits: LauncherRankingLimits
  ) -> [LauncherItem] {
    var counts: [LauncherItemKind: Int] = [:]
    var capped: [LauncherItem] = []
    capped.reserveCapacity(min(items.count, limits.maxTotal))
    for item in items {
      let current = counts[item.kind, default: 0]
      guard current < limits.cap(for: item.kind) else { continue }
      counts[item.kind] = current + 1
      capped.append(item)
      if capped.count == limits.maxTotal { break }
    }
    return capped
  }

  private static func deduplicate(_ items: [LauncherItem]) -> [LauncherItem] {
    var seen: Set<String> = []
    var result: [LauncherItem] = []
    result.reserveCapacity(items.count)
    for item in items where seen.insert(item.id).inserted {
      result.append(item)
    }
    return result
  }

  private static func score(item: LauncherItem, fullQuery: String, terms: [String]) -> Int? {
    let foldedTitle = LauncherText.fold(item.title)
    let foldedSubtitle = LauncherText.fold(item.subtitle)
    let foldedKeywords = item.keywords.map(LauncherText.fold)
    let titleWords = LauncherText.wordTokens(in: item.title)
    let subtitleWords = LauncherText.wordTokens(in: item.subtitle)

    var total = 0
    if foldedTitle == fullQuery {
      total += 1000
    } else if foldedKeywords.contains(fullQuery) {
      total += 900
    } else if foldedTitle.hasPrefix(fullQuery) {
      total += 450
    } else if foldedKeywords.contains(where: { $0.hasPrefix(fullQuery) }) {
      total += 380
    }

    for term in terms {
      if foldedTitle == term {
        total += 500
      } else if foldedKeywords.contains(term) {
        total += 460
      } else if foldedTitle.hasPrefix(term) {
        total += 400
      } else if foldedKeywords.contains(where: { $0.hasPrefix(term) }) {
        total += 350
      } else if titleWords.contains(where: { $0.hasPrefix(term) }) {
        total += 260
      } else if foldedTitle.contains(term) {
        total += 120
      } else if foldedKeywords.contains(where: { $0.contains(term) }) {
        total += 100
      } else if subtitleWords.contains(where: { $0.hasPrefix(term) }) {
        total += 70
      } else if foldedSubtitle.contains(term) {
        total += 40
      } else {
        return nil
      }
    }
    return total
  }
}
