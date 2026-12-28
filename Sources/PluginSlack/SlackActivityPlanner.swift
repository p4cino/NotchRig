import Foundation
import NotchPluginSDK

/// The Live Activity announcing new mentions. It names how many, never what they say: the notch
/// is visible to anyone standing behind the user.
enum SlackActivityPlanner {
  static let key = "mentions"
  /// The alert ends by itself after this many seconds.
  static let lifetime: TimeInterval = 20

  static func activity(unreadCount: Int) -> LiveActivity {
    LiveActivity(
      key: key,
      title: "Slack mentions",
      systemImage: "text.bubble",
      content: .text(unreadCount == 1 ? "1 mention" : "\(unreadCount) mentions"),
      priority: .standard)
  }
}
