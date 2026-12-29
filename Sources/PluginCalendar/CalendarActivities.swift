import Foundation
import NotchPluginSDK

enum ActivityKey {
  static let current = "meeting.current"
  static let upcoming = "meeting.upcoming"
}

enum CommandKey {
  static let joinCurrent = "meeting.join.current"
  static let joinNext = "meeting.join.next"
  static let refresh = "calendar.refresh"
  static let connect = "calendar.connect"
}

extension CalendarEvent {
  var systemImage: String { link == nil ? "calendar" : "video" }

  /// Counts down to the start. The range is fixed, so publishing it again changes nothing.
  func upcomingActivity(leadTime: TimeInterval) -> LiveActivity {
    LiveActivity(
      key: ActivityKey.upcoming,
      title: title,
      systemImage: systemImage,
      content: .countdown(start - leadTime...start),
      priority: .timeSensitive,
      relevantContexts: [.meeting],
      action: link.map { _ in .init(title: L10n.string("Join"), commandKey: CommandKey.joinNext) }
    )
  }

  var currentActivity: LiveActivity {
    LiveActivity(
      key: ActivityKey.current,
      title: title,
      systemImage: systemImage,
      content: .text(L10n.string("Now")),
      relevantContexts: [.meeting],
      action: link.map { _ in .init(title: L10n.string("Join"), commandKey: CommandKey.joinCurrent)
      }
    )
  }
}
