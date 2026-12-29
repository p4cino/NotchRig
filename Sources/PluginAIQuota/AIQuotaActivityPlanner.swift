import NotchPluginSDK

/// Decides what the notch shows. At most one activity, and none while nothing needs attention: the
/// compact notch has room for about four.
enum AIQuotaActivityPlanner {
  static let warningKey = "warning"

  /// A raised warning with the numbers to show.
  struct Warning: Hashable, Sendable {
    var provider: QuotaProviderID
    var window: QuotaWindow
  }

  /// `warnings` are the raised alerts the user has not seen. The fullest one is named, the others
  /// are counted.
  static func activity(for warnings: [Warning]) -> LiveActivity? {
    // On a tie the first one, which is the first in the provider order.
    guard
      let worst = warnings.reduce(
        nil as Warning?,
        { best, next in
          guard let best else { return next }
          return next.window.usedFraction > best.window.usedFraction ? next : best
        })
    else { return nil }
    let others = warnings.count - 1
    let suffix = others > 0 ? " +\(others)" : ""
    return LiveActivity(
      key: warningKey,
      title: L10n.string("AI quota"),
      systemImage: "gauge.with.dots.needle.67percent",
      content: .text("\(worst.provider.shortTitle) \(worst.window.percent)%\(suffix)"),
      priority: .timeSensitive
    )
  }
}
