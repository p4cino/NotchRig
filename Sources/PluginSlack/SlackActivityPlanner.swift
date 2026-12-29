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
      title: L10n.string("Slack mentions"),
      systemImage: "text.bubble",
      content: .text(
        unreadCount == 1
          ? L10n.string("1 mention") : L10n.format("%lld mentions", unreadCount)),
      priority: .standard)
  }
}
