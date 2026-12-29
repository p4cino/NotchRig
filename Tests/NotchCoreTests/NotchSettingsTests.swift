import Foundation
import NotchTestSupport
import Testing

@testable import NotchCore

@MainActor
struct NotchSettingsTests {
  private let store = InMemoryStore()

  private func load(_ json: String) -> NotchSettings {
    store.setData(Data(json.utf8), forKey: NotchSettings.storageKey)
    return NotchSettings(store: store)
  }

  @Test func persistsEveryChange() {
    let settings = NotchSettings(store: store)
    settings.values.theme = .classicBlack
    settings.values.displayPolicy = .pinned("DISPLAY-UUID")
    settings.values.triggerMode = .clickOnly
    settings.values.hoverOpenDelay = 0.35
    settings.values.hoverCloseDelay = 0.75
    settings.values.isHiddenFromScreenCapture = true
    settings.values.visibleActivityLimit = 3
    settings.setEnabled(false, for: ProbePlugin.manifest.id)

    #expect(NotchSettings(store: store).values == settings.values)
  }

  @Test func writesNothingUntilUserChangesSomething() {
    let settings = NotchSettings(store: store)
    settings.values.theme = .liquidGlass
    #expect(store.storage.isEmpty)
  }

  @Test func decodesLegacyJSONWithoutTriggerFields() {
    let settings = load(
      #"{"theme": "classicBlack", "displayPolicy": "primaryDisplay", "visibleActivityLimit": 3}"#
    )

    #expect(settings.values.theme == .classicBlack)
    #expect(settings.values.displayPolicy == .primaryDisplay)
    #expect(settings.values.triggerMode == .hoverAndClick)
    #expect(settings.values.hoverOpenDelay == HoverStateMachine.Timing.enterDwell)
    #expect(settings.values.hoverCloseDelay == HoverStateMachine.Timing.exitGrace)
    #expect(settings.values.visibleActivityLimit == 3)
  }

  @Test func keepsValidValuesWhenOthersAreUnknown() {
    let settings = load(
      #"{"theme": "neon", "displayPolicy": "builtInDisplay", "triggerMode": "voice"}"#)

    #expect(settings.values.theme == .liquidGlass)
    #expect(settings.values.displayPolicy == .builtInDisplay)
    #expect(settings.values.triggerMode == .hoverAndClick)
  }

  @Test func fallsBackForUnknownOrEmptyPinnedDisplayPolicy() {
    #expect(
      load(#"{"displayPolicy": "unknownPolicy"}"#).values.displayPolicy == .followActiveDisplay)
    #expect(
      load(#"{"displayPolicy": {"pinned": ""}}"#).values.displayPolicy == .followActiveDisplay)
    #expect(
      load(#"{"displayPolicy": {"pinned": "   "}}"#).values.displayPolicy == .followActiveDisplay)
    #expect(
      load(#"{"displayPolicy": {"pinned": "  UUID-1 \n"}}"#).values.displayPolicy
        == .pinned("UUID-1"))
  }

  @Test func rejectsInvalidDisplayPolicyDirectlyOnDecode() {
    let decoder = JSONDecoder()
    #expect(throws: (any Error).self) {
      _ = try decoder.decode(DisplayPolicy.self, from: Data(#""unknownPolicy""#.utf8))
    }
    #expect(throws: (any Error).self) {
      _ = try decoder.decode(DisplayPolicy.self, from: Data(#"{"pinned": ""}"#.utf8))
    }
    #expect(throws: (any Error).self) {
      _ = try decoder.decode(DisplayPolicy.self, from: Data(#"{"pinned": "   "}"#.utf8))
    }
  }

  @Test func fallsBackToDefaultsWhenDataIsCorrupted() {
    #expect(load("not json").values == NotchSettings.Values())
  }

  @Test func clampsActivityLimit() {
    #expect(load(#"{"visibleActivityLimit": 99}"#).values.visibleActivityLimit == 3)

    let settings = NotchSettings(store: InMemoryStore())
    settings.values.visibleActivityLimit = 0
    #expect(settings.values.visibleActivityLimit == 1)
  }

  @Test func clampsAndSanitizesHoverDelays() {
    let decoded = load(#"{"hoverOpenDelay": -0.5, "hoverCloseDelay": 9.0}"#)
    #expect(decoded.values.hoverOpenDelay == NotchSettings.hoverOpenDelayRange.lowerBound)
    #expect(decoded.values.hoverCloseDelay == NotchSettings.hoverCloseDelayRange.upperBound)

    let settings = NotchSettings(store: InMemoryStore())
    settings.values.hoverOpenDelay = 5.0
    #expect(settings.values.hoverOpenDelay == NotchSettings.hoverOpenDelayRange.upperBound)
    settings.values.hoverOpenDelay = -1.0
    #expect(settings.values.hoverOpenDelay == NotchSettings.hoverOpenDelayRange.lowerBound)
    settings.values.hoverOpenDelay = .nan
    #expect(settings.values.hoverOpenDelay == HoverStateMachine.Timing.enterDwell)
    settings.values.hoverOpenDelay = .infinity
    #expect(settings.values.hoverOpenDelay == HoverStateMachine.Timing.enterDwell)

    settings.values.hoverCloseDelay = 0.0
    #expect(settings.values.hoverCloseDelay == NotchSettings.hoverCloseDelayRange.lowerBound)
    settings.values.hoverCloseDelay = 10.0
    #expect(settings.values.hoverCloseDelay == NotchSettings.hoverCloseDelayRange.upperBound)
    settings.values.hoverCloseDelay = .nan
    #expect(settings.values.hoverCloseDelay == HoverStateMachine.Timing.exitGrace)
    settings.values.hoverCloseDelay = .infinity
    #expect(settings.values.hoverCloseDelay == HoverStateMachine.Timing.exitGrace)
  }

  @Test func userDefaultsStoreRoundTrips() throws {
    let suite = "NotchSettingsTests.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = UserDefaultsStore(defaults: defaults)

    store.setData(Data([1, 2]), forKey: "key")
    #expect(store.data(forKey: "key") == Data([1, 2]))
    store.setData(nil, forKey: "key")
    #expect(store.data(forKey: "key") == nil)
  }
}
