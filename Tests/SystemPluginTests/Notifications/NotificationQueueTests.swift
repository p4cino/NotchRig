import Foundation
import Testing

@testable import PluginNotifications

@Suite("NotificationQueue")
struct NotificationQueueTests {
  private let baseDate = Date(timeIntervalSince1970: 1_767_000_000)

  private func item(
    _ id: String,
    offset: TimeInterval = 0,
    bundleID: String = "com.apple.mail",
    isRead: Bool = false
  ) -> NotificationItem {
    NotificationItem(
      id: id,
      bundleID: bundleID,
      appName: "Mail",
      title: "Title \(id)",
      body: "Body \(id)",
      receivedAt: baseDate.addingTimeInterval(offset),
      isRead: isRead
    )
  }

  @Test func ordersNewestFirstIncludingEqualTimestamps() {
    var queue = NotificationQueue(capacity: 10)
    queue.enqueue(item("a", offset: 10))
    queue.enqueue(item("b", offset: 20))
    queue.enqueue(item("c", offset: 20))
    queue.enqueue(item("d", offset: 5))

    #expect(queue.items.map(\.id) == ["c", "b", "a", "d"])
  }

  @Test func deduplicatesByIDAndRejectsEmptyID() {
    var queue = NotificationQueue(capacity: 10)
    let rejectedEmpty = queue.enqueue(item("   "))
    let acceptedFirst = queue.enqueue(item("dup-1", offset: 10))
    let rejectedDuplicate = queue.enqueue(item("dup-1", offset: 99))
    #expect(!rejectedEmpty)
    #expect(acceptedFirst)
    #expect(!rejectedDuplicate)
    #expect(queue.count == 1)
    #expect(queue.items.first?.receivedAt == baseDate.addingTimeInterval(10))
  }

  @Test func enforcesCapacityByDroppingOldest() {
    var queue = NotificationQueue(capacity: 3)
    let added1 = queue.enqueue(item("1", offset: 1))
    let added2 = queue.enqueue(item("2", offset: 2))
    let added3 = queue.enqueue(item("3", offset: 3))
    let added4 = queue.enqueue(item("4", offset: 4))
    #expect(added1 && added2 && added3 && added4)
    #expect(queue.items.map(\.id) == ["4", "3", "2"])

    // Older item than current window is immediately evicted and returns false.
    let addedOlder = queue.enqueue(item("0", offset: 0))
    #expect(!addedOlder)
    #expect(queue.items.map(\.id) == ["4", "3", "2"])

    let evicted = queue.setCapacity(2)
    #expect(evicted == ["2"])
    #expect(queue.items.map(\.id) == ["4", "3"])
  }

  @Test func dismissAndMarkReadUpdateUnreadCount() {
    var queue = NotificationQueue(capacity: 10)
    queue.enqueue(item("1", offset: 1))
    queue.enqueue(item("2", offset: 2))
    queue.enqueue(item("3", offset: 3))

    #expect(queue.unreadCount == 3)
    #expect(queue.newestUnread?.id == "3")

    let marked3 = queue.markRead(id: "3")
    let marked3Again = queue.markRead(id: "3")
    #expect(marked3)
    #expect(!marked3Again)
    #expect(queue.unreadCount == 2)
    #expect(queue.newestUnread?.id == "2")

    let dismissed2 = queue.dismiss(id: "2")
    let dismissed2Again = queue.dismiss(id: "2")
    #expect(dismissed2)
    #expect(!dismissed2Again)
    #expect(queue.count == 2)
    #expect(queue.unreadCount == 1)

    let markedRemaining = queue.markAllRead()
    #expect(markedRemaining == 1)
    #expect(queue.unreadCount == 0)
    #expect(queue.newestUnread == nil)

    queue.dismissAll()
    #expect(queue.isEmpty)
  }

  @Test func sanitizesControlCharactersWhitespaceAndCapsLengths() {
    let longApp = String(repeating: "A", count: NotificationItem.maxAppNameLength + 40)
    let longTitle = String(repeating: "T", count: NotificationItem.maxTitleLength + 40)
    let longBody = String(repeating: "B", count: NotificationItem.maxBodyLength + 100)

    let sanitized = NotificationItem(
      id: "  id\nwith\u{0007}controls  ",
      bundleID: "  COM.Example.App\r\n",
      appName: "  \(longApp)  ",
      title: "  \(longTitle)  ",
      body: "line1\n\nline2\u{0000}\tline3 \(longBody)",
      receivedAt: baseDate
    )

    #expect(!sanitized.id.contains("\n"))
    #expect(!sanitized.id.contains("\u{0007}"))
    #expect(sanitized.bundleID == "com.example.app")
    #expect(sanitized.appName.count <= NotificationItem.maxAppNameLength)
    #expect(sanitized.title.count <= NotificationItem.maxTitleLength)
    #expect(sanitized.body.count <= NotificationItem.maxBodyLength)
    #expect(sanitized.body.hasPrefix("line1 line2 line3 "))
  }

  @Test func emptyDisplayFieldsFallBackSafely() {
    let fallback = NotificationItem(
      id: "x",
      bundleID: "com.example.app",
      appName: "   ",
      title: "\n\t",
      body: "  ",
      receivedAt: baseDate
    )
    #expect(fallback.appName == "com.example.app")
    #expect(fallback.title == "Notification")
    #expect(fallback.body.isEmpty)
  }

  @Test func stripsUnicodeFormatBidiSeparatorsAndCapsFallbackAppName() {
    let longBundle = "com.example." + String(repeating: "x", count: 140)
    let zwjEmoji = "\u{1F468}\u{200D}\u{1F4BB}"
    let sanitized = NotificationItem(
      id: "id\u{200B}\u{202E}\u{200D}1",
      bundleID: longBundle + "\u{200B}",
      appName: "   \u{200B}   ",
      title: "\u{202A}Hello\u{202E} \(zwjEmoji)\u{FEFF}",
      body: "first\u{2028}second\u{2029}third\u{200B}\u{2066}fourth\u{2069} \(zwjEmoji)",
      receivedAt: baseDate
    )

    #expect(sanitized.id == "id1")
    #expect(!sanitized.bundleID.contains("\u{200B}"))
    #expect(sanitized.appName.count == NotificationItem.maxAppNameLength)
    #expect(sanitized.title == "Hello \(zwjEmoji)")
    #expect(sanitized.body == "first second thirdfourth \(zwjEmoji)")
  }

  @Test func rejectsInvisibleOnlyIDAndNonFiniteDates() {
    var queue = NotificationQueue(capacity: 10)
    let invisibleAdded = queue.enqueue(
      NotificationItem(
        id: "  \u{200B}\u{200C}\u{202E}\u{FEFF}\u{061C}  ",
        bundleID: "com.apple.mail",
        appName: "Mail",
        title: "Invisible",
        body: "",
        receivedAt: baseDate
      )
    )
    let nanAdded = queue.enqueue(
      NotificationItem(
        id: "nan-date",
        bundleID: "com.apple.mail",
        appName: "Mail",
        title: "NaN",
        body: "",
        receivedAt: Date(timeIntervalSinceReferenceDate: .nan)
      )
    )
    let infAdded = queue.enqueue(
      NotificationItem(
        id: "inf-date",
        bundleID: "com.apple.mail",
        appName: "Mail",
        title: "Inf",
        body: "",
        receivedAt: Date(timeIntervalSinceReferenceDate: .infinity)
      )
    )

    #expect(!invisibleAdded)
    #expect(!nanAdded)
    #expect(!infAdded)
    #expect(queue.isEmpty)
  }
}
