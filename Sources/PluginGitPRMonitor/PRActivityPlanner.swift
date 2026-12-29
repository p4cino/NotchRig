import NotchPluginSDK

/// Chooses which Live Activities the current snapshot deserves. Pure.
///
/// Priority order, most urgent first:
/// 1. failing CI on a pull request the user authored (`timeSensitive`),
/// 2. unread review requests and running CI (`standard`),
/// 3. everything passing (`ambient`).
///
/// Drafts are left out of the CI summary: their checks are often red on purpose.
enum PRActivityPlanner {
  static let ciKey = "ci"
  static let reviewsKey = "reviews"
  static let openFailingCommandKey = "open-failing"
  static let openReviewCommandKey = "open-review"
  static let allKeys = [ciKey, reviewsKey]

  static func activities(
    for snapshot: PullRequestSnapshot, unreadReviewIDs: Set<String>
  ) -> [LiveActivity] {
    [ciActivity(for: snapshot), reviewsActivity(for: snapshot, unread: unreadReviewIDs)]
      .compactMap { $0 }
  }

  private static func ciActivity(for snapshot: PullRequestSnapshot) -> LiveActivity? {
    let tracked = snapshot.authored.filter { !$0.isDraft }
    let failing = tracked.filter { $0.ci == .failing }.count
    let running = tracked.filter { $0.ci == .pending }.count
    if failing > 0 {
      return LiveActivity(
        key: ciKey, title: L10n.string("CI failing"), systemImage: "xmark.octagon.fill",
        content: .text(L10n.format("%lld failing", failing)), priority: .timeSensitive,
        relevantContexts: [.development],
        action: .init(title: L10n.string("Open"), commandKey: openFailingCommandKey))
    }
    if running > 0 {
      return LiveActivity(
        key: ciKey, title: L10n.string("CI running"), systemImage: "clock.arrow.circlepath",
        content: .text(L10n.format("%lld running", running)), priority: .standard,
        relevantContexts: [.development])
    }
    guard tracked.contains(where: { $0.ci == .passing }) else { return nil }
    return LiveActivity(
      key: ciKey, title: L10n.string("CI passing"), systemImage: "checkmark.circle.fill",
      content: .text(L10n.string("All passing")), priority: .ambient,
      relevantContexts: [.development])
  }

  private static func reviewsActivity(
    for snapshot: PullRequestSnapshot, unread: Set<String>
  ) -> LiveActivity? {
    let count = snapshot.reviewRequests.filter { unread.contains($0.id) }.count
    guard count > 0 else { return nil }
    return LiveActivity(
      key: reviewsKey, title: L10n.string("Review requested"), systemImage: "eye.circle.fill",
      content: .text(
        count == 1 ? L10n.string("1 review") : L10n.format("%lld reviews", count)),
      priority: .standard,
      relevantContexts: [.development],
      action: .init(title: L10n.string("Open"), commandKey: openReviewCommandKey))
  }
}
