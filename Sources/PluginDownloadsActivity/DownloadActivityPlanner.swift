import Foundation
import NotchPluginSDK

/// A download that finished, kept in memory for the expanded view.
struct FinishedDownload: Hashable, Sendable, Identifiable {
  let id: Int
  let name: String
  /// `nil` for a folder.
  let size: Int64?
}

/// Decides which Live Activities the downloads get. The compact notch fits about four or five in
/// all, so downloads never take more than `limit` of them.
enum DownloadActivityPlanner {
  static let limit = 2
  static let symbol = "arrow.down.circle"
  static let finishedSymbol = "checkmark.circle"
  static let summaryKey = "downloads.summary"

  static func progressKey(_ id: Int) -> String { "downloads.progress.\(id)" }
  static func finishedKey(_ id: Int) -> String { "downloads.finished.\(id)" }
  static func revealCommandKey(_ id: Int) -> String { "downloads.reveal.\(id)" }

  /// - Parameters:
  ///   - downloads: In progress, oldest first.
  ///   - finished: Still shown, oldest first.
  ///
  /// With room for everything, each download gets an activity. Otherwise the newest finished file
  /// keeps one, because it is what the user can act on, and the running downloads share the other:
  /// the one download, or a summary such as "3 downloads". Without a finished file, three or more
  /// downloads are one summary.
  static func plan(downloads: [TrackedDownload], finished: [FinishedDownload]) -> [LiveActivity] {
    let newestFinished = Array(finished.reversed())
    if newestFinished.count + downloads.count <= limit {
      return newestFinished.map(finishedActivity) + downloads.map(progressActivity)
    }
    var plan: [LiveActivity] = []
    if let newest = newestFinished.first {
      plan.append(finishedActivity(newest))
    }
    if downloads.isEmpty {
      plan += newestFinished.dropFirst().prefix(limit - plan.count).map(finishedActivity)
    } else if downloads.count == 1, let only = downloads.first {
      plan.append(progressActivity(only))
    } else {
      plan.append(summaryActivity(downloads))
    }
    return plan
  }

  private static func progressActivity(_ download: TrackedDownload) -> LiveActivity {
    LiveActivity(
      key: progressKey(download.id),
      title: download.title,
      systemImage: symbol,
      content: content(received: download.received, fraction: download.fraction)
    )
  }

  private static func summaryActivity(_ downloads: [TrackedDownload]) -> LiveActivity {
    let received = downloads.reduce(0) { $0 + $1.received }
    let expected = downloads.compactMap { $0.expected.flatMap { $0 > 0 ? $0 : nil } }
    // A total only counts when every download has one: a partial sum would be an invented figure.
    let fraction =
      expected.count == downloads.count
      ? min(max(Double(received) / Double(expected.reduce(0, +)), 0), 1) : nil
    return LiveActivity(
      key: summaryKey,
      title: L10n.format("%lld downloads", downloads.count),
      systemImage: symbol,
      content: content(received: received, fraction: fraction)
    )
  }

  private static func finishedActivity(_ download: FinishedDownload) -> LiveActivity {
    LiveActivity(
      key: finishedKey(download.id),
      title: download.name,
      systemImage: finishedSymbol,
      content: .text(
        download.size.map { L10n.format("Finished · %@", ByteSize.format($0)) }
          ?? L10n.string("Finished")),
      action: LiveActivity.Action(
        title: L10n.string("Reveal"), commandKey: revealCommandKey(download.id))
    )
  }

  private static func content(received: Int64, fraction: Double?) -> LiveActivity.Content {
    guard let fraction else { return .text(ByteSize.format(received)) }
    // Whole percents, so that the notch is not republished for noise.
    return .progress((fraction * 100).rounded() / 100)
  }
}

/// Sizes as Finder writes them: powers of 1000.
enum ByteSize {
  static func format(_ bytes: Int64) -> String {
    let units = ["KB", "MB", "GB", "TB"]
    guard bytes >= 1000 else { return "\(max(bytes, 0)) B" }
    var value = Double(bytes)
    var unit = 0
    repeat {
      value /= 1000
      unit += 1
    } while value >= 999.95 && unit < units.count
    return unit == 1 ? "\(Int(value.rounded())) KB" : "\(oneDecimal(value)) \(units[unit - 1])"
  }

  private static func oneDecimal(_ value: Double) -> String {
    let tenths = Int((value * 10).rounded())
    return "\(tenths / 10).\(tenths % 10)"
  }
}
