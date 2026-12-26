import Foundation
import NotchPluginSDK
import Testing

@testable import PluginGitPRMonitor

struct PRActivityPlannerTests {
  // MARK: Fixtures

  private func plannerPR(
    _ number: Int,
    ci: CIState = .none,
    isDraft: Bool = false,
    role: PullRequestRole = .authored
  ) -> PullRequest {
    PullRequest(
      ref: PullRequestRef(owner: "octo", repository: "hello", number: number),
      title: "PR \(number)",
      author: "ola",
      url: URL(string: "https://github.com/octo/hello/pull/\(number)") ?? URL(fileURLWithPath: "/"),
      isDraft: isDraft,
      role: role,
      ci: ci,
      hasConflicts: false,
      updatedAt: nil
    )
  }

  private func plannerSnapshot(
    authored: [PullRequest] = [], reviews: [PullRequest] = []
  ) -> PullRequestSnapshot {
    PullRequestSnapshot(
      authored: authored,
      reviewRequests: reviews,
      fetchedAt: Date(timeIntervalSince1970: 0),
      rateLimit: nil
    )
  }

  private func plannerActivities(
    authored: [PullRequest] = [], reviews: [PullRequest] = [], unread: Set<String> = []
  ) -> [LiveActivity] {
    PRActivityPlanner.activities(
      for: plannerSnapshot(authored: authored, reviews: reviews), unreadReviewIDs: unread)
  }

  private func plannerActivity(_ key: String, in activities: [LiveActivity]) -> LiveActivity? {
    activities.first { $0.key == key }
  }

  // MARK: Empty and CI

  @Test func emptySnapshotProducesNoActivities() {
    #expect(plannerActivities().isEmpty)
  }

  @Test func failingCIIsTimeSensitiveAndOpensFailingPRs() throws {
    let activities = plannerActivities(authored: [plannerPR(1, ci: .failing)])
    let activity = try #require(plannerActivity(PRActivityPlanner.ciKey, in: activities))

    #expect(activities.count == 1)
    #expect(activity.content == .text("1 failing"))
    #expect(activity.priority == .timeSensitive)
    #expect(activity.action?.commandKey == PRActivityPlanner.openFailingCommandKey)
    #expect(activity.relevantContexts.contains(.development))
  }

  @Test func failingCICountsEveryFailingPR() throws {
    let activities = plannerActivities(authored: [
      plannerPR(1, ci: .failing), plannerPR(2, ci: .failing),
    ])
    let activity = try #require(plannerActivity(PRActivityPlanner.ciKey, in: activities))
    #expect(activity.content == .text("2 failing"))
  }

  @Test func pendingCIIsStandardAndHasNoAction() throws {
    let activities = plannerActivities(authored: [
      plannerPR(1, ci: .pending), plannerPR(2, ci: .pending),
    ])
    let activity = try #require(plannerActivity(PRActivityPlanner.ciKey, in: activities))

    #expect(activity.content == .text("2 running"))
    #expect(activity.priority == .standard)
    #expect(activity.action == nil)
  }

  @Test func passingCIIsAmbientAllPassing() throws {
    let activities = plannerActivities(authored: [plannerPR(1, ci: .passing)])
    let activity = try #require(plannerActivity(PRActivityPlanner.ciKey, in: activities))

    #expect(activity.content == .text("All passing"))
    #expect(activity.priority == .ambient)
  }

  @Test func failingCIWinsOverPendingAndPassing() throws {
    let activities = plannerActivities(authored: [
      plannerPR(1, ci: .passing), plannerPR(2, ci: .pending), plannerPR(3, ci: .failing),
    ])
    let ci = activities.filter { $0.key == PRActivityPlanner.ciKey }
    #expect(ci.count == 1)
    #expect(ci.first?.content == .text("1 failing"))
  }

  @Test func pendingWinsOverPassing() throws {
    let activities = plannerActivities(authored: [
      plannerPR(1, ci: .passing), plannerPR(2, ci: .pending),
    ])
    let activity = try #require(plannerActivity(PRActivityPlanner.ciKey, in: activities))
    #expect(activity.content == .text("1 running"))
  }

  @Test func draftsAreExcludedFromCISummary() throws {
    let onlyDraft = plannerActivities(authored: [plannerPR(1, ci: .failing, isDraft: true)])
    #expect(onlyDraft.isEmpty)

    let draftAndPassing = plannerActivities(authored: [
      plannerPR(1, ci: .failing, isDraft: true), plannerPR(2, ci: .passing),
    ])
    let activity = try #require(
      plannerActivity(PRActivityPlanner.ciKey, in: draftAndPassing))
    #expect(activity.content == .text("All passing"))
  }

  @Test func prsWithoutChecksProduceNoCIActivity() {
    let activities = plannerActivities(authored: [plannerPR(1, ci: .none)])
    #expect(plannerActivity(PRActivityPlanner.ciKey, in: activities) == nil)
  }

  // MARK: Review requests

  @Test func unreadReviewIsStandardAndOpensReview() throws {
    let review = plannerPR(7, role: .reviewRequested)
    let activities = plannerActivities(reviews: [review], unread: [review.id])
    let activity = try #require(plannerActivity(PRActivityPlanner.reviewsKey, in: activities))

    #expect(activities.count == 1)
    #expect(activity.content == .text("1 review"))
    #expect(activity.priority == .standard)
    #expect(activity.action?.commandKey == PRActivityPlanner.openReviewCommandKey)
  }

  @Test func multipleUnreadReviewsArePluralized() throws {
    let reviews = (1...3).map { plannerPR($0, role: .reviewRequested) }
    let activities = plannerActivities(reviews: reviews, unread: Set(reviews.map(\.id)))
    let activity = try #require(plannerActivity(PRActivityPlanner.reviewsKey, in: activities))
    #expect(activity.content == .text("3 reviews"))
  }

  @Test func seenReviewRequestsProduceNoActivity() {
    let review = plannerPR(7, role: .reviewRequested)
    let activities = plannerActivities(reviews: [review], unread: [])
    #expect(activities.isEmpty)
  }

  @Test func unreadIDsOutsideTheSnapshotAreIgnored() throws {
    let review = plannerPR(7, role: .reviewRequested)
    let none = plannerActivities(reviews: [review], unread: ["octo/hello#99"])
    #expect(none.isEmpty)

    let mixed = plannerActivities(reviews: [review], unread: [review.id, "octo/hello#99"])
    let activity = try #require(plannerActivity(PRActivityPlanner.reviewsKey, in: mixed))
    #expect(activity.content == .text("1 review"))
  }

  // MARK: Combined

  @Test func failingCIOutranksUnreadReviews() throws {
    let review = plannerPR(7, role: .reviewRequested)
    let activities = plannerActivities(
      authored: [plannerPR(1, ci: .failing)], reviews: [review], unread: [review.id])

    #expect(activities.count == 2)
    #expect(Set(activities.map(\.key)).count == 2)
    let ci = try #require(plannerActivity(PRActivityPlanner.ciKey, in: activities))
    let reviews = try #require(plannerActivity(PRActivityPlanner.reviewsKey, in: activities))
    #expect(ci.priority > reviews.priority)
  }

  @Test func everyActivityKeyIsListedInAllKeys() {
    let review = plannerPR(7, role: .reviewRequested)
    let activities = plannerActivities(
      authored: [plannerPR(1, ci: .failing)], reviews: [review], unread: [review.id])
    #expect(!activities.isEmpty)
    for activity in activities {
      #expect(PRActivityPlanner.allKeys.contains(activity.key))
    }
    #expect(
      Set(PRActivityPlanner.allKeys) == [PRActivityPlanner.ciKey, PRActivityPlanner.reviewsKey])
  }
}
