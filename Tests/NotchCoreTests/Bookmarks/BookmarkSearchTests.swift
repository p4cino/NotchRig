import Foundation
import Testing

@testable import PluginBookmarks

struct BookmarkSearchTests {
  private let date = Date(timeIntervalSinceReferenceDate: 0)

  private func bookmark(
    _ number: Int, title: String, url: String = "https://example.com/x", tags: [String] = [],
    note: String = ""
  ) -> Bookmark {
    Bookmark(
      id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", number))!, url: url,
      title: title, folderID: nil, tags: tags, note: note, createdAt: date, updatedAt: date)
  }

  private func search(_ query: String, in bookmarks: [Bookmark]) -> [Int] {
    BookmarkSearchIndex(bookmarks).search(query).map { id in
      bookmarks.firstIndex { $0.id == id }! + 1
    }
  }

  @Test func emptyQueryListsEverythingInLibraryOrder() {
    let all = [bookmark(1, title: "A"), bookmark(2, title: "B")]
    #expect(search("", in: all) == [1, 2])
    #expect(search("  \n ", in: all) == [1, 2])
    #expect(search("!!!", in: all) == [1, 2])
  }

  @Test func findsInEachField() {
    let all = [
      bookmark(1, title: "Swift concurrency"),
      bookmark(2, title: "Other", url: "https://developer.apple.com/documentation"),
      bookmark(3, title: "Another", tags: ["reading-list"]),
      bookmark(4, title: "Fourth", note: "remember the keynote"),
    ]
    #expect(search("concurrency", in: all) == [1])
    #expect(search("apple", in: all) == [2])
    #expect(search("reading", in: all) == [3])
    #expect(search("keynote", in: all) == [4])
    #expect(search("nothing", in: all).isEmpty)
  }

  @Test func ignoresCaseAndDiacritics() {
    let all = [
      bookmark(1, title: "Żółw w Łodzi"), bookmark(2, title: "Café Crème", tags: ["Müsli"]),
    ]
    #expect(search("ZOLW", in: all) == [1])
    #expect(search("łodzi", in: all) == [1])
    #expect(search("lodzi", in: all) == [1])
    #expect(search("CAFE creme", in: all) == [2])
    #expect(search("musli", in: all) == [2])
    #expect(search("müsli", in: all) == [2])
  }

  @Test func everyWordMustMatchInAnyOrderAndAnyField() {
    let all = [
      bookmark(1, title: "Swift book", tags: ["mac"]),
      bookmark(2, title: "Swift", note: "mac app"),
      bookmark(3, title: "Rust book"),
    ]
    #expect(search("mac swift", in: all) == [1, 2])
    #expect(search("book swift mac", in: all) == [1])
    #expect(search("swift rust", in: all).isEmpty)
  }

  @Test func matchesInsideWords() {
    #expect(search("hub", in: [bookmark(1, title: "GitHub")]) == [1])
  }

  @Test func ranksTitleThenTagThenUrlThenNote() {
    let all = [
      bookmark(1, title: "Zed", note: "has swift"),
      bookmark(2, title: "Yak", url: "https://swift.org/"),
      bookmark(3, title: "Xan", tags: ["swift"]),
      bookmark(4, title: "Swift"),
    ]
    #expect(search("swift", in: all) == [4, 3, 2, 1])
  }

  @Test func equalScoresKeepLibraryOrder() {
    let all = [
      bookmark(1, title: "Doc A"), bookmark(2, title: "Doc B"), bookmark(3, title: "Doc C"),
    ]
    #expect(search("doc", in: all) == [1, 2, 3])
  }

  @Test func scalesToTheLimit() {
    let all = (1...5000).map { bookmark($0, title: "Page \($0)", url: "https://example.com/\($0)") }
    let index = BookmarkSearchIndex(all)
    #expect(index.search("page 4999").count == 1)
    #expect(index.search("example").count == 5000)
  }
}
