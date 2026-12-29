import Foundation
import NotchTestSupport
import Testing

@testable import NotchCore

/// Display fixtures shared by the per-display settings tests.
private enum DisplayConfigFixture {
  static let builtIn = DisplayMetrics(
    id: 1,
    frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
    isBuiltIn: true,
    stableID: "BUILT-IN-UUID",
    name: "Built-in Display"
  )

  static let external = DisplayMetrics(
    id: 2,
    frame: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
    stableID: "EXTERNAL-UUID",
    name: "Studio Display"
  )

  /// Same name as `external`, different physical display.
  static let twinExternal = DisplayMetrics(
    id: 3,
    frame: CGRect(x: 4072, y: 0, width: 2560, height: 1440),
    stableID: "TWIN-UUID",
    name: "Studio Display"
  )
}

@MainActor
struct DisplayConfigurationTests {
  private let store = InMemoryStore()

  private func load(_ json: String) -> NotchSettings {
    store.setData(Data(json.utf8), forKey: NotchSettings.storageKey)
    return NotchSettings(store: store)
  }

  private func decodeConfiguration(_ json: String) throws -> DisplayConfiguration {
    try JSONDecoder().decode(DisplayConfiguration.self, from: Data(json.utf8))
  }

  // MARK: Defaults and fallback

  @Test func unconfiguredDisplaysUseGlobalSettings() {
    let settings = NotchSettings(store: store)
    settings.values.theme = .classicBlack
    settings.values.triggerMode = .clickOnly

    for displayID in [nil, "UNKNOWN-UUID"] as [String?] {
      let effective = settings.effective(forDisplay: displayID)
      #expect(effective.isNotchShown)
      #expect(effective.theme == .classicBlack)
      #expect(effective.triggerMode == .clickOnly)
      #expect(effective.hiddenPlugins.isEmpty)
    }
  }

  @Test func freshSettingsDefaultToShownWithDefaultLook() {
    let effective = NotchSettings(store: store).effective(forDisplay: "ANY-UUID")
    #expect(effective == EffectiveDisplaySettings())
    #expect(effective.isNotchShown)
    #expect(effective.theme == .liquidGlass)
    #expect(effective.triggerMode == .hoverAndClick)
  }

  @Test func globalChangesFollowUnconfiguredDisplaysOnly() {
    let settings = NotchSettings(store: store)
    settings.setConfiguration(
      DisplayConfiguration(theme: .liquidGlass), forDisplay: DisplayConfigFixture.external.stableID)

    settings.values.theme = .classicBlack

    #expect(
      settings.effective(forDisplay: DisplayConfigFixture.builtIn.stableID).theme
        == .classicBlack)
    #expect(
      settings.effective(forDisplay: DisplayConfigFixture.external.stableID).theme
        == .liquidGlass)
  }

  // MARK: Overrides apply to their own display only

  @Test func hidingTheNotchAffectsOnlyThatDisplay() {
    let settings = NotchSettings(store: store)
    settings.setConfiguration(
      DisplayConfiguration(isNotchShown: false), forDisplay: DisplayConfigFixture.external.stableID)

    #expect(!settings.effective(forDisplay: DisplayConfigFixture.external.stableID).isNotchShown)
    #expect(settings.effective(forDisplay: DisplayConfigFixture.builtIn.stableID).isNotchShown)
    #expect(settings.effective(forDisplay: nil).isNotchShown)
  }

  @Test func themeOverrideAffectsOnlyThatDisplay() {
    let settings = NotchSettings(store: store)
    settings.values.theme = .liquidGlass
    settings.setConfiguration(
      DisplayConfiguration(theme: .classicBlack), forDisplay: DisplayConfigFixture.external.stableID
    )

    #expect(
      settings.effective(forDisplay: DisplayConfigFixture.external.stableID).theme
        == .classicBlack)
    #expect(
      settings.effective(forDisplay: DisplayConfigFixture.builtIn.stableID).theme
        == .liquidGlass)
  }

  @Test func triggerModeOverrideAffectsOnlyThatDisplay() {
    let settings = NotchSettings(store: store)
    settings.values.triggerMode = .hoverAndClick
    settings.setConfiguration(
      DisplayConfiguration(triggerMode: .clickOnly),
      forDisplay: DisplayConfigFixture.external.stableID)

    #expect(
      settings.effective(forDisplay: DisplayConfigFixture.external.stableID).triggerMode
        == .clickOnly)
    #expect(
      settings.effective(forDisplay: DisplayConfigFixture.builtIn.stableID).triggerMode
        == .hoverAndClick)
  }

  @Test func hiddenPluginsApplyOnlyToThatDisplay() {
    let settings = NotchSettings(store: store)
    settings.setConfiguration(
      DisplayConfiguration(hiddenPlugins: ["weather", "calendar"]),
      forDisplay: DisplayConfigFixture.external.stableID)

    #expect(
      settings.effective(forDisplay: DisplayConfigFixture.external.stableID).hiddenPlugins
        == ["weather", "calendar"])
    #expect(
      settings.effective(forDisplay: DisplayConfigFixture.builtIn.stableID).hiddenPlugins
        .isEmpty)
  }

  // MARK: Persistence and reconnect

  @Test func configurationSurvivesRelaunch() {
    let settings = NotchSettings(store: store)
    settings.setConfiguration(
      DisplayConfiguration(
        isNotchShown: false,
        theme: .classicBlack,
        triggerMode: .clickOnly,
        hiddenPlugins: ["weather"],
        lastKnownName: "Studio Display"),
      forDisplay: DisplayConfigFixture.external.stableID)

    let relaunched = NotchSettings(store: store)
    #expect(
      relaunched.configuration(forDisplay: DisplayConfigFixture.external.stableID)
        == DisplayConfiguration(
          isNotchShown: false,
          theme: .classicBlack,
          triggerMode: .clickOnly,
          hiddenPlugins: ["weather"],
          lastKnownName: "Studio Display"))
    #expect(
      relaunched.effective(forDisplay: DisplayConfigFixture.external.stableID)
        == EffectiveDisplaySettings(
          isNotchShown: false,
          theme: .classicBlack,
          triggerMode: .clickOnly,
          hiddenPlugins: ["weather"]))
  }

  @Test func configurationOfDisconnectedDisplayIsRetained() {
    let settings = NotchSettings(store: store)
    settings.setConfiguration(
      DisplayConfiguration(theme: .classicBlack),
      forDisplay: DisplayConfigFixture.twinExternal.stableID)

    // The display is unplugged: it is absent from the connected list, but its entry stays.
    let connected = [DisplayConfigFixture.builtIn]
    #expect(connected.allSatisfy { $0.stableID != DisplayConfigFixture.twinExternal.stableID })

    let relaunched = NotchSettings(store: store)
    #expect(
      relaunched.values.displayConfigurations[DisplayConfigFixture.twinExternal.stableID]?.theme
        == .classicBlack)

    // Plugging it back in applies the stored configuration again.
    #expect(
      relaunched.effective(forDisplay: DisplayConfigFixture.twinExternal.stableID).theme
        == .classicBlack)
  }

  @Test func reorderedOrRenumberedDisplaysKeepTheirConfiguration() {
    let settings = NotchSettings(store: store)
    settings.setConfiguration(
      DisplayConfiguration(isNotchShown: false),
      forDisplay: DisplayConfigFixture.external.stableID)
    settings.setConfiguration(
      DisplayConfiguration(theme: .classicBlack),
      forDisplay: DisplayConfigFixture.builtIn.stableID)

    // Same physical displays, opposite order, and the external one has a new numeric ID.
    let renumberedExternal = DisplayMetrics(
      id: 42,
      frame: DisplayConfigFixture.external.frame,
      stableID: DisplayConfigFixture.external.stableID,
      name: DisplayConfigFixture.external.name)
    let reordered = [renumberedExternal, DisplayConfigFixture.builtIn]

    let relaunched = NotchSettings(store: store)
    let policy = DisplayPolicy.pinned(DisplayConfigFixture.external.stableID)
    let host = policy.display(among: reordered, pointer: .zero)
    #expect(host?.id == 42)

    let hostID = host?.stableID
    #expect(!relaunched.effective(forDisplay: hostID).isNotchShown)
    #expect(
      relaunched.effective(forDisplay: DisplayConfigFixture.builtIn.stableID).theme
        == .classicBlack)
  }

  // MARK: Identification

  @Test func displayWithoutStableIDFallsBackToNumericID() {
    let display = DisplayMetrics(id: 77, frame: .zero)
    #expect(display.stableID == "77")
  }

  @Test func displaysWithIdenticalNamesHaveDistinctStableIDs() {
    #expect(DisplayConfigFixture.external.name == DisplayConfigFixture.twinExternal.name)
    #expect(DisplayConfigFixture.external.stableID != DisplayConfigFixture.twinExternal.stableID)

    let settings = NotchSettings(store: store)
    settings.setConfiguration(
      DisplayConfiguration(isNotchShown: false),
      forDisplay: DisplayConfigFixture.external.stableID)

    #expect(!settings.effective(forDisplay: DisplayConfigFixture.external.stableID).isNotchShown)
    #expect(settings.effective(forDisplay: DisplayConfigFixture.twinExternal.stableID).isNotchShown)
  }

  @Test func pinnedPolicyToMissingDisplayFallsBackToPrimary() {
    let displays = [DisplayConfigFixture.external, DisplayConfigFixture.builtIn]
    let host = DisplayPolicy.pinned("MISSING-UUID").display(among: displays, pointer: .zero)
    #expect(host == DisplayConfigFixture.builtIn)
    #expect(host?.frame.origin == .zero)
  }

  @Test func pinnedPolicyToConnectedDisplayPicksIt() {
    let displays = [DisplayConfigFixture.builtIn, DisplayConfigFixture.twinExternal]
    let host = DisplayPolicy.pinned(DisplayConfigFixture.twinExternal.stableID)
      .display(among: displays, pointer: .zero)
    #expect(host == DisplayConfigFixture.twinExternal)
  }

  // MARK: Migration from settings without displayConfigurations

  @Test func legacySettingsDecodeWithEmptyDisplayConfigurations() {
    let settings = load(
      #"{"theme":"classicBlack","displayPolicy":"followActiveDisplay","triggerMode":"clickOnly","pluginOverrides":{"x":false}}"#
    )

    #expect(settings.values.theme == .classicBlack)
    #expect(settings.values.displayPolicy == .followActiveDisplay)
    #expect(settings.values.triggerMode == .clickOnly)
    #expect(settings.values.pluginOverrides == ["x": false])
    #expect(settings.values.displayConfigurations.isEmpty)
    #expect(
      settings.effective(forDisplay: DisplayConfigFixture.external.stableID)
        == EffectiveDisplaySettings(theme: .classicBlack, triggerMode: .clickOnly))
  }

  @Test func legacySettingsKeepWorkingAfterAddingConfigurations() {
    _ = load(#"{"theme":"classicBlack","displayPolicy":"builtInDisplay"}"#)
    let settings = NotchSettings(store: store)
    settings.setConfiguration(
      DisplayConfiguration(isNotchShown: false), forDisplay: DisplayConfigFixture.external.stableID)

    let relaunched = NotchSettings(store: store)
    #expect(relaunched.values.theme == .classicBlack)
    #expect(relaunched.values.displayPolicy == .builtInDisplay)
    #expect(!relaunched.effective(forDisplay: DisplayConfigFixture.external.stableID).isNotchShown)
  }

  // MARK: Tolerant decoding and round-trips

  @Test func unknownValuesInsideConfigurationDecodeToNil() throws {
    let configuration = try decodeConfiguration(
      #"{"theme":"neon","isNotchShown":"yes","triggerMode":"voice","lastKnownName":"Studio"}"#)

    #expect(configuration.theme == nil)
    #expect(configuration.isNotchShown == nil)
    #expect(configuration.triggerMode == nil)
    #expect(configuration.hiddenPlugins.isEmpty)
    #expect(configuration.lastKnownName == "Studio")
    #expect(configuration.overridesNothing)
  }

  @Test func unknownValuesInsideStoredConfigurationDoNotFailSettings() {
    let settings = load(
      #"{"theme":"classicBlack","displayConfigurations":{"EXTERNAL-UUID":{"theme":"neon","isNotchShown":false}}}"#
    )

    #expect(settings.values.theme == .classicBlack)
    let configuration = settings.configuration(forDisplay: "EXTERNAL-UUID")
    #expect(configuration.theme == nil)
    #expect(configuration.isNotchShown == false)
  }

  @Test func emptyObjectDecodesToOverridesNothing() throws {
    let configuration = try decodeConfiguration("{}")
    #expect(configuration == DisplayConfiguration())
    #expect(configuration.overridesNothing)
  }

  @Test func configurationRoundTripsThroughJSON() throws {
    let original = DisplayConfiguration(
      isNotchShown: false,
      theme: .classicBlack,
      triggerMode: .clickOnly,
      hiddenPlugins: ["weather", "calendar"],
      lastKnownName: "Studio Display")

    let data = try JSONEncoder().encode(original)
    let decoded = try JSONDecoder().decode(DisplayConfiguration.self, from: data)
    #expect(decoded == original)
  }

  @Test func settingsRoundTripWithDisplayConfigurations() throws {
    let settings = NotchSettings(store: store)
    settings.values.theme = .classicBlack
    settings.setConfiguration(
      DisplayConfiguration(theme: .liquidGlass, hiddenPlugins: ["weather"]),
      forDisplay: DisplayConfigFixture.external.stableID)
    settings.setConfiguration(
      DisplayConfiguration(isNotchShown: false),
      forDisplay: DisplayConfigFixture.builtIn.stableID)

    let data = try JSONEncoder().encode(settings.values)
    let decoded = try JSONDecoder().decode(NotchSettings.Values.self, from: data)
    #expect(decoded == settings.values)
    #expect(decoded.displayConfigurations.count == 2)
  }

  // MARK: Mutation helpers

  @Test func settingAnOverridesNothingConfigurationRemovesEntry() {
    let settings = NotchSettings(store: store)
    settings.setConfiguration(
      DisplayConfiguration(theme: .classicBlack), forDisplay: DisplayConfigFixture.external.stableID
    )
    #expect(settings.values.displayConfigurations[DisplayConfigFixture.external.stableID] != nil)

    settings.setConfiguration(
      DisplayConfiguration(), forDisplay: DisplayConfigFixture.external.stableID)

    #expect(settings.values.displayConfigurations[DisplayConfigFixture.external.stableID] == nil)
    #expect(settings.values.displayConfigurations.isEmpty)
    #expect(NotchSettings(store: store).values.displayConfigurations.isEmpty)
  }

  @Test func resetConfigurationRemovesEntryAndPersists() {
    let settings = NotchSettings(store: store)
    settings.setConfiguration(
      DisplayConfiguration(isNotchShown: false, hiddenPlugins: ["weather"]),
      forDisplay: DisplayConfigFixture.external.stableID)
    settings.setConfiguration(
      DisplayConfiguration(theme: .classicBlack),
      forDisplay: DisplayConfigFixture.builtIn.stableID)

    settings.resetConfiguration(forDisplay: DisplayConfigFixture.external.stableID)

    #expect(
      settings.configuration(forDisplay: DisplayConfigFixture.external.stableID)
        == DisplayConfiguration())
    #expect(
      settings.effective(forDisplay: DisplayConfigFixture.external.stableID)
        == EffectiveDisplaySettings())
    let relaunched = NotchSettings(store: store)
    #expect(
      relaunched.values.displayConfigurations.keys.sorted()
        == [DisplayConfigFixture.builtIn.stableID])
  }

  @Test func unknownDisplayHasEmptyConfiguration() {
    let settings = NotchSettings(store: store)
    #expect(settings.configuration(forDisplay: "NEVER-SEEN") == DisplayConfiguration())
  }
}

@MainActor
struct DisplayConfigurationDamagedEntryTests {
  @Test func oneDamagedEntryDoesNotDropTheOtherDisplays() throws {
    let json = Data(
      """
      {"displayConfigurations":{"GOOD":{"theme":"classicBlack"},"BAD":"garbage"}}
      """.utf8)
    let values = try JSONDecoder().decode(NotchSettings.Values.self, from: json)
    #expect(values.displayConfigurations["GOOD"]?.theme == .classicBlack)
    #expect(values.displayConfigurations["BAD"] == nil)
  }
}
