import NotchPluginSDK
import Observation

/// A Live Activity together with its publisher.
public struct PublishedActivity: Identifiable, Hashable, Sendable {
  public let id: ContributionID
  public let category: PluginCategory?
  public fileprivate(set) var activity: LiveActivity
  /// Order of first publication. Updates keep it, so refreshing never reshuffles the notch.
  fileprivate let sequence: UInt64
}

/// Decides which Live Activities are visible at the same time and in which order.
///
/// Ranking, most significant first:
/// 1. critical priority (always outranks Smart Context, priority level, and custom ordering),
/// 2. relevance to the current Smart Context (outranks priority level and custom ordering),
/// 3. priority level (outranks custom ordering),
/// 4. custom plugin priority order from ``NotchSettings/Values/activityPriorityOrder`` (breaks
///    ties among equal-priority activities; unlisted plugins rank after listed ones),
/// 5. most recently started (breaks remaining ties, including within the same plugin).
@Observable
@MainActor
public final class LiveActivityCoordinator {
  /// Context inferred from the frontmost app. An active Focus filter may override it.
  public var inferredContext: SmartContext?
  public var focusPolicy = FocusFilterPolicy.unrestricted

  private var activities: [ContributionID: PublishedActivity] = [:]
  @ObservationIgnored private var nextSequence: UInt64 = 0
  private let settings: NotchSettings

  public init(settings: NotchSettings) {
    self.settings = settings
  }

  public var smartContext: SmartContext? {
    focusPolicy.context ?? inferredContext
  }

  /// Every activity the Focus filter allows, in display order.
  public var ranked: [PublishedActivity] {
    let context = smartContext
    let orderRanks = customOrderRanks()
    return activities.values
      .filter { focusPolicy.allows($0.activity, from: $0.id.plugin, category: $0.category) }
      .sorted {
        rank($0, in: context, customOrderRanks: orderRanks)
          > rank($1, in: context, customOrderRanks: orderRanks)
      }
  }

  /// Activities shown simultaneously in the compact notch.
  public var visible: [PublishedActivity] {
    Array(ranked.prefix(settings.values.visibleActivityLimit))
  }

  func publish(_ activity: LiveActivity, from plugin: PluginID, category: PluginCategory? = nil) {
    let id = ContributionID(plugin: plugin, key: activity.key)
    if let existing = activities[id] {
      activities[id] = PublishedActivity(
        id: id,
        category: existing.category ?? category,
        activity: activity,
        sequence: existing.sequence
      )
    } else {
      activities[id] = PublishedActivity(
        id: id,
        category: category,
        activity: activity,
        sequence: nextSequence
      )
      nextSequence += 1
    }
  }

  func end(key: String, from plugin: PluginID) {
    activities[ContributionID(plugin: plugin, key: key)] = nil
  }

  func endAll(from plugin: PluginID) {
    activities = activities.filter { $0.key.plugin != plugin }
  }

  private func customOrderRanks() -> [PluginID: Int] {
    let order = settings.values.activityPriorityOrder
    guard !order.isEmpty else { return [:] }
    var ranks: [PluginID: Int] = [:]
    ranks.reserveCapacity(order.count)
    for (index, plugin) in order.enumerated() where ranks[plugin] == nil {
      ranks[plugin] = Int.max - index
    }
    return ranks
  }

  private func rank(
    _ item: PublishedActivity,
    in context: SmartContext?,
    customOrderRanks: [PluginID: Int]
  ) -> (Int, Int, Int, Int, UInt64) {
    let activity = item.activity
    let isRelevant = context.map(activity.relevantContexts.contains) ?? false
    let customOrderRank = customOrderRanks[item.id.plugin] ?? 0
    return (
      activity.priority == .critical ? 1 : 0,
      isRelevant ? 1 : 0,
      activity.priority.rawValue,
      customOrderRank,
      item.sequence
    )
  }
}
