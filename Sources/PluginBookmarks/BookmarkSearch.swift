import Foundation

/// Instant search over title, URL, tags and note. Plain Swift, case and diacritics ignored.
///
/// The text of every bookmark is folded once, when the index is built; a query then only folds
/// itself.
struct BookmarkSearchIndex: Sendable {
  private struct Entry: Sendable {
    let id: Bookmark.ID
    let title: String
    let url: String
    let tags: [String]
    let note: String
  }

  private let entries: [Entry]

  init(_ bookmarks: [Bookmark]) {
    entries = bookmarks.map {
      Entry(
        id: $0.id,
        title: BookmarkText.fold($0.title),
        url: BookmarkText.fold($0.url),
        tags: $0.tags.map(BookmarkText.fold),
        note: BookmarkText.fold($0.note)
      )
    }
  }

  /// Ids of the bookmarks that contain every word of `query`, best match first; equally good
  /// matches keep the order of the library (most recent first). An empty query returns all.
  func search(_ query: String) -> [Bookmark.ID] {
    let terms = BookmarkText.words(in: query)
    guard !terms.isEmpty else { return entries.map(\.id) }
    var matches: [(id: Bookmark.ID, score: Int, position: Int)] = []
    for (position, entry) in entries.enumerated() {
      guard let score = score(entry, for: terms) else { continue }
      matches.append((entry.id, score, position))
    }
    matches.sort { $0.score == $1.score ? $0.position < $1.position : $0.score > $1.score }
    return matches.map(\.id)
  }

  /// `nil` unless every term occurs somewhere. Per term the best field counts: title, then a
  /// tag, then the URL, then the note.
  private func score(_ entry: Entry, for terms: [String]) -> Int? {
    var total = 0
    for term in terms {
      if entry.title.contains(term) {
        total += 4
      } else if entry.tags.contains(where: { $0.contains(term) }) {
        total += 3
      } else if entry.url.contains(term) {
        total += 2
      } else if entry.note.contains(term) {
        total += 1
      } else {
        return nil
      }
    }
    return total
  }
}
