import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import NotchCore

@MainActor
struct LiveActivityCoordinatorTests {
  private let settings: NotchSettings
  private let coordinator: LiveActivityCoordinator
  private let media = PluginID("test.media")
  private let calendar = PluginID("test.calendar")

  init() {
    settings = NotchSettings(store: InMemoryStore())
    coordinator = LiveActivityCoordinator(settings: settings)
  }

  private var rankedKeys: [String] { coordinator.ranked.map(\.id.key) }

  @Test func showsSeveralActivitiesUpToLimit() {
    for key in ["a", "b", "c"] {
      coordinator.publish(.stub(key), from: media)
    }
    #expect(coordinator.visible.map(\.id.key) == ["c", "b"])

    settings.values.visibleActivityLimit = 3
    #expect(coordinator.visible.map(\.id.key) == ["c", "b", "a"])
  }

  @Test func ordersByPriorityThenRecency() {
    coordinator.publish(.stub("urgent", priority: .timeSensitive), from: media)
    coordinator.publish(.stub("older"), from: media)
    coordinator.publish(.stub("newer"), from: calendar)
    coordinator.publish(.stub("ambient", priority: .ambient), from: media)

    #expect(rankedKeys == ["urgent", "newer", "older", "ambient"])
  }

  @Test func contextOutranksPriorityButNotCritical() {
    coordinator.publish(.stub("song", priority: .ambient, contexts: [.media]), from: media)
    coordinator.publish(
      .stub("event", priority: .timeSensitive, contexts: [.meeting]), from: calendar)
    coordinator.publish(.stub("call", priority: .critical), from: calendar)
    #expect(rankedKeys == ["call", "event", "song"])

    coordinator.inferredContext = .media
    #expect(rankedKeys == ["call", "song", "event"])
  }

  @Test func focusFilterOverridesInferredContext() {
    coordinator.publish(.stub("song", contexts: [.media]), from: media)
    coordinator.publish(.stub("event", contexts: [.meeting]), from: calendar)
    coordinator.inferredContext = .media
    coordinator.focusPolicy = FocusFilterPolicy(context: .meeting)

    #expect(coordinator.smartContext == .meeting)
    #expect(rankedKeys == ["event", "song"])
  }

  @Test func focusFilterHidesAndRestoresActivities() {
    coordinator.publish(.stub("song"), from: media)
    coordinator.publish(.stub("event", priority: .timeSensitive), from: calendar)
    coordinator.publish(.stub("call", priority: .critical), from: calendar)

    coordinator.focusPolicy = FocusFilterPolicy(minimumPriority: .timeSensitive)
    #expect(rankedKeys == ["call", "event"])
    coordinator.focusPolicy = FocusFilterPolicy(minimumPriority: .critical)
    #expect(rankedKeys == ["call"])
    coordinator.focusPolicy = .unrestricted
    #expect(rankedKeys == ["call", "event", "song"])
  }

  @Test func updateReplacesContentWithoutReordering() {
    coordinator.publish(.stub("first"), from: media)
    coordinator.publish(.stub("second"), from: media)

    var updated = LiveActivity.stub("first")
    updated.content = .progress(0.5)
    coordinator.publish(updated, from: media)

    #expect(rankedKeys == ["second", "first"])
    #expect(coordinator.ranked.last?.activity.content == .progress(0.5))
  }

  @Test func sameKeyFromDifferentPluginsDoesNotCollide() {
    coordinator.publish(.stub("shared"), from: media)
    coordinator.publish(.stub("shared"), from: calendar)
    #expect(coordinator.ranked.count == 2)

    coordinator.end(key: "shared", from: media)
    #expect(coordinator.ranked.map(\.id.plugin) == [calendar])
  }

  @Test func endAllAffectsOnlyThatPlugin() {
    coordinator.publish(.stub("a"), from: media)
    coordinator.publish(.stub("b"), from: media)
    coordinator.publish(.stub("c"), from: calendar)
    coordinator.endAll(from: media)

    #expect(rankedKeys == ["c"])
  }

  @Test(arguments: [
    ("com.apple.dt.Xcode", SmartContext.development),
    ("com.jetbrains.intellij", .development),
    ("us.zoom.xos", .meeting),
    ("com.microsoft.teams2", .meeting),
    ("com.spotify.client", .media),
  ])
  func infersContextFromFrontmostApp(bundleIdentifier: String, expected: SmartContext) {
    #expect(SmartContextResolver.context(forBundleIdentifier: bundleIdentifier) == expected)
  }

  @Test func infersNoContextFromUnknownApp() {
    #expect(SmartContextResolver.context(forBundleIdentifier: "com.example.app") == nil)
    #expect(SmartContextResolver.context(forBundleIdentifier: nil) == nil)
  }
}
