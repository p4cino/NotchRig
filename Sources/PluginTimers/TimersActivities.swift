import Foundation
import NotchPluginSDK

enum ActivityKey {
  static let session = "session"
  static let stopwatch = "stopwatch"
}

extension TimersModel.Session {
  var title: String {
    switch kind {
    case .focus: L10n.string("Focus")
    case .pomodoro(.focus(let round)): L10n.format("Pomodoro %lld", round)
    case .pomodoro(.shortBreak): L10n.string("Short Break")
    case .pomodoro(.longBreak): L10n.string("Long Break")
    }
  }

  var systemImage: String {
    switch kind {
    case .focus, .pomodoro(.focus): "timer"
    case .pomodoro(.shortBreak), .pomodoro(.longBreak): "cup.and.saucer"
    }
  }

  func liveActivity(at now: Date) -> LiveActivity {
    let content: LiveActivity.Content =
      switch countdown.phase {
      case .running(let endsAt): .countdown(min(now, endsAt)...endsAt)
      case .paused(let remaining): .text(TimeFormat.clock(remaining))
      }
    return LiveActivity(
      key: ActivityKey.session,
      title: title,
      systemImage: countdown.isPaused ? "pause" : systemImage,
      content: content,
      relevantContexts: [.focus, .development]
    )
  }
}

extension Stopwatch {
  var liveActivity: LiveActivity {
    let content: LiveActivity.Content =
      switch phase {
      case .running(let since): .elapsed(since: since)
      case .paused(let elapsed): .text(TimeFormat.clock(elapsed))
      }
    return LiveActivity(
      key: ActivityKey.stopwatch,
      title: L10n.string("Stopwatch"),
      systemImage: isPaused ? "pause" : "stopwatch",
      content: content
    )
  }
}

extension LiveActivity {
  static let focusComplete = LiveActivity(
    key: ActivityKey.session,
    title: L10n.string("Focus"),
    systemImage: "checkmark.circle",
    content: .text(L10n.string("Done")),
    priority: .timeSensitive,
    relevantContexts: [.focus, .development]
  )
}

enum TimeFormat {
  /// Formats a duration as `m:ss` or `h:mm:ss`.
  static func clock(_ interval: TimeInterval) -> String {
    guard interval.isFinite, interval > 0 else { return "0:00" }
    let seconds = Int(min(interval, TimeInterval(Int.max / 2)).rounded())
    let (hours, minutes) = (seconds / 3600, seconds / 60 % 60)
    let tail = twoDigits(seconds % 60)
    return hours > 0 ? "\(hours):\(twoDigits(minutes)):\(tail)" : "\(minutes):\(tail)"
  }

  private static func twoDigits(_ value: Int) -> String {
    value < 10 ? "0\(value)" : "\(value)"
  }
}
