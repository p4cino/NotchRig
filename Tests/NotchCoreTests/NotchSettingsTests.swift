import Foundation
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
    settings.values.displayPolicy = .primaryDisplay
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

  @Test func keepsValidValuesWhenOthersAreUnknown() {
    let settings = load(#"{"theme": "neon", "displayPolicy": "builtInDisplay"}"#)

    #expect(settings.values.theme == .liquidGlass)
    #expect(settings.values.displayPolicy == .builtInDisplay)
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
