import Foundation
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import NotchCore

@MainActor
struct CustomPriorityOrderTests {
  private let media = PluginID("test.media")
  private let calendar = PluginID("test.calendar")
  private let timers = PluginID("test.timers")
  private let build = PluginID("test.build")

  private func loadSettings(_ json: String) -> NotchSettings {
    let store = InMemoryStore()
    store.setData(Data(json.utf8), forKey: NotchSettings.storageKey)
    return NotchSettings(store: store)
  }

  private func makeCoordinator(order: [PluginID] = []) -> (NotchSettings, LiveActivityCoordinator) {
    let settings = NotchSettings(store: InMemoryStore())
    settings.values.activityPriorityOrder = order
    return (settings, LiveActivityCoordinator(settings: settings))
  }

  // MARK: - Settings decoding, normalization, and persistence

  @Test func decodesLegacyJSONMissingPriorityOrderAsEmpty() {
    let settings = loadSettings(
      #"{"theme": "classicBlack", "displayPolicy": "primaryDisplay", "visibleActivityLimit": 3}"#
    )

    #expect(settings.values.activityPriorityOrder.isEmpty)
    #expect(settings.values.theme == .classicBlack)
    #expect(settings.values.displayPolicy == .primaryDisplay)
    #expect(settings.values.visibleActivityLimit == 3)
  }

  @Test(arguments: [
    #"{"theme": "classicBlack", "visibleActivityLimit": 3, "activityPriorityOrder": "invalid"}"#,
    #"{"theme": "classicBlack", "visibleActivityLimit": 3, "activityPriorityOrder": 42}"#,
    #"{"theme": "classicBlack", "visibleActivityLimit": 3, "activityPriorityOrder": {"a": 1}}"#,
    #"{"theme": "classicBlack", "visibleActivityLimit": 3, "activityPriorityOrder": ["test.a", 7]}"#,
    #"{"theme": "classicBlack", "visibleActivityLimit": 3, "activityPriorityOrder": null}"#,
  ])
  func corruptPriorityOrderFallsBackWithoutLosingSiblings(_ json: String) {
    let settings = loadSettings(json)

    #expect(settings.values.activityPriorityOrder.isEmpty)
    #expect(settings.values.theme == .classicBlack)
    #expect(settings.values.visibleActivityLimit == 3)
  }

  @Test func normalizesDuplicatesAndEmptyEntriesOnDecodeAndAssignment() {
    let decoded = loadSettings(
      #"{"activityPriorityOrder": ["", "   ", " test.alpha ", "test.beta", "test.alpha", "\n\t", "  test.beta  ", "test.gamma"]}"#
    )
    #expect(
      decoded.values.activityPriorityOrder == [
        PluginID("test.alpha"),
        PluginID("test.beta"),
        PluginID("test.gamma"),
      ])

    let settings = NotchSettings(store: InMemoryStore())
    settings.values.activityPriorityOrder = [
      PluginID(""),
      PluginID("   "),
      calendar,
      PluginID("  \(media.rawValue) \n"),
      calendar,
      media,
      timers,
    ]
    #expect(settings.values.activityPriorityOrder == [calendar, media, timers])
  }

  @Test func capsPriorityOrderLengthOnDecodeAndAssignment() {
    let count = NotchSettings.maxActivityPriorityOrderCount + 20
    let rawIDs = (0..<count).map { PluginID("test.plugin.\($0)") }

    let settings = NotchSettings(store: InMemoryStore())
    settings.values.activityPriorityOrder = rawIDs
    #expect(
      settings.values.activityPriorityOrder.count == NotchSettings.maxActivityPriorityOrderCount)
    #expect(settings.values.activityPriorityOrder.first == PluginID("test.plugin.0"))
    #expect(
      settings.values.activityPriorityOrder.last
        == PluginID("test.plugin.\(NotchSettings.maxActivityPriorityOrderCount - 1)"))

    let jsonArray = rawIDs.map { "\"\($0.rawValue)\"" }.joined(separator: ",")
    let decoded = loadSettings("{\"activityPriorityOrder\": [\(jsonArray)]}")
    #expect(
      decoded.values.activityPriorityOrder.count == NotchSettings.maxActivityPriorityOrderCount)
    #expect(decoded.values.activityPriorityOrder == settings.values.activityPriorityOrder)
  }

  @Test func persistsPriorityOrderRoundTrip() {
    let store = InMemoryStore()
    let settings = NotchSettings(store: store)
    settings.values.activityPriorityOrder = [timers, media, calendar]

    #expect(NotchSettings(store: store).values.activityPriorityOrder == [timers, media, calendar])
  }

  @Test func writesNothingWhenNormalizedOrderIsUnchanged() {
    let store = InMemoryStore()
    let settings = NotchSettings(store: store)
    settings.values.activityPriorityOrder = [PluginID(""), PluginID("   ")]
    #expect(store.storage.isEmpty)
  }

  // MARK: - Ranking behavior

  @Test func emptyPriorityOrderPreservesRecencyTieBreaking() {
    let (_, coordinator) = makeCoordinator(order: [])
    coordinator.publish(.stub("first"), from: media)
    coordinator.publish(.stub("second"), from: calendar)
    coordinator.publish(.stub("third"), from: timers)

    #expect(coordinator.ranked.map(\.id.key) == ["third", "second", "first"])
    #expect(coordinator.visible.map(\.id.key) == ["third", "second"])
  }

  @Test func listedPluginsOutrankUnlistedAndEarlierWinsTies() {
    let (_, coordinator) = makeCoordinator(order: [media, timers])
    coordinator.publish(.stub("unlisted-newest"), from: build)
    coordinator.publish(.stub("timers-activity"), from: timers)
    coordinator.publish(.stub("media-oldest"), from: media)
    coordinator.publish(.stub("calendar-unlisted"), from: calendar)

    #expect(
      coordinator.ranked.map(\.id.key) == [
        "media-oldest",
        "timers-activity",
        "calendar-unlisted",
        "unlisted-newest",
      ])
    #expect(coordinator.visible.map(\.id.key) == ["media-oldest", "timers-activity"])
  }

  @Test func criticalAlwaysOutranksCustomOrder() {
    let (_, coordinator) = makeCoordinator(order: [media, timers])
    coordinator.publish(.stub("media-critical", priority: .critical), from: media)
    coordinator.publish(.stub("unlisted-critical", priority: .critical), from: build)
    coordinator.publish(.stub("timers-critical", priority: .critical), from: timers)
    coordinator.publish(.stub("media-standard", priority: .standard), from: media)

    #expect(
      coordinator.ranked.map(\.id.key) == [
        "media-critical",
        "timers-critical",
        "unlisted-critical",
        "media-standard",
      ])
  }

  @Test func smartContextOutranksCustomOrder() {
    let (_, coordinator) = makeCoordinator(order: [timers, media])
    coordinator.publish(.stub("timers-std", priority: .standard), from: timers)
    coordinator.publish(
      .stub("unlisted-meeting", priority: .ambient, contexts: [.meeting]), from: build)
    coordinator.publish(
      .stub("media-meeting", priority: .ambient, contexts: [.meeting]), from: media)
    coordinator.inferredContext = .meeting

    #expect(
      coordinator.ranked.map(\.id.key) == [
        "media-meeting",
        "unlisted-meeting",
        "timers-std",
      ])
  }

  @Test func higherPriorityLevelAlwaysOutranksCustomOrder() {
    let (_, coordinator) = makeCoordinator(order: [media, calendar, timers])
    coordinator.publish(.stub("media-ambient", priority: .ambient), from: media)
    coordinator.publish(.stub("unlisted-urgent", priority: .timeSensitive), from: build)
    coordinator.publish(.stub("timers-standard", priority: .standard), from: timers)
    coordinator.publish(.stub("calendar-ambient", priority: .ambient), from: calendar)

    #expect(
      coordinator.ranked.map(\.id.key) == [
        "unlisted-urgent",
        "timers-standard",
        "media-ambient",
        "calendar-ambient",
      ])
  }

  @Test func multipleActivitiesFromSamePluginPreserveRecency() {
    let (_, coordinator) = makeCoordinator(order: [media, calendar])
    coordinator.publish(.stub("media-1"), from: media)
    coordinator.publish(.stub("calendar-1"), from: calendar)
    coordinator.publish(.stub("media-2"), from: media)
    coordinator.publish(.stub("media-3"), from: media)

    var updated = LiveActivity.stub("media-1")
    updated.content = .progress(0.75)
    coordinator.publish(updated, from: media)

    #expect(
      coordinator.ranked.map(\.id.key) == [
        "media-3",
        "media-2",
        "media-1",
        "calendar-1",
      ])
    #expect(coordinator.ranked[2].activity.content == .progress(0.75))
  }

  @Test func dynamicUpdatesImmediatelyReorderRankedAndVisible() {
    let (settings, coordinator) = makeCoordinator()
    coordinator.publish(.stub("media"), from: media)
    coordinator.publish(.stub("calendar"), from: calendar)
    coordinator.publish(.stub("timers"), from: timers)

    #expect(coordinator.ranked.map(\.id.key) == ["timers", "calendar", "media"])
    #expect(coordinator.visible.map(\.id.key) == ["timers", "calendar"])

    settings.values.activityPriorityOrder = [media, calendar]
    #expect(coordinator.ranked.map(\.id.key) == ["media", "calendar", "timers"])
    #expect(coordinator.visible.map(\.id.key) == ["media", "calendar"])

    settings.values.activityPriorityOrder = [calendar, timers, media]
    #expect(coordinator.ranked.map(\.id.key) == ["calendar", "timers", "media"])
    #expect(coordinator.visible.map(\.id.key) == ["calendar", "timers"])

    settings.values.activityPriorityOrder = []
    #expect(coordinator.ranked.map(\.id.key) == ["timers", "calendar", "media"])
    #expect(coordinator.visible.map(\.id.key) == ["timers", "calendar"])
  }

  @Test func focusFilterStillFiltersBeforeCustomOrder() {
    let (_, coordinator) = makeCoordinator(order: [media, calendar])
    coordinator.publish(.stub("media-std", priority: .standard), from: media)
    coordinator.publish(.stub("calendar-urgent", priority: .timeSensitive), from: calendar)
    coordinator.focusPolicy = FocusFilterPolicy(minimumPriority: .timeSensitive)

    #expect(coordinator.ranked.map(\.id.key) == ["calendar-urgent"])
  }
}
