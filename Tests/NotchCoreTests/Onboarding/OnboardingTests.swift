import Foundation
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import NotchCore

/// Plugins of the onboarding tests. They count how often each one is created and started.
@MainActor
final class OnboardingLog {
  var created: [String] = []
  var started: [String] = []
  var stopped: [String] = []
}

/// Supplies the manifest of one fake plugin type; the registry reads it from the type.
@MainActor
protocol OnboardingTag {
  static var manifest: PluginManifest { get }
}

@MainActor
final class OnboardingFakePlugin<Tag: OnboardingTag>: NotchPlugin {
  static var manifest: PluginManifest { Tag.manifest }
  private let log: OnboardingLog

  init(log: OnboardingLog) {
    self.log = log
    log.created.append(Tag.manifest.id.rawValue)
  }

  func start(context: PluginContext) {
    log.started.append(Tag.manifest.id.rawValue)
  }

  func stop() {
    log.stopped.append(Tag.manifest.id.rawValue)
  }
}

enum OnboardingQuietTag: OnboardingTag { static let manifest = OnboardingFixtures.quiet }
enum OnboardingCalendarTag: OnboardingTag { static let manifest = OnboardingFixtures.calendar }
enum OnboardingLoudTag: OnboardingTag { static let manifest = OnboardingFixtures.loud }
enum OnboardingOptInTag: OnboardingTag { static let manifest = OnboardingFixtures.optIn }

@MainActor
enum OnboardingFixtures {
  static func manifest(
    _ id: String,
    category: PluginCategory = .productivity,
    isEnabledByDefault: Bool = true,
    permissions: Set<PluginPermission> = []
  ) -> PluginManifest {
    PluginManifest(
      id: PluginID(id), name: id.capitalized, summary: "About \(id).", category: category,
      systemImage: "ant", isEnabledByDefault: isEnabledByDefault, permissions: permissions)
  }

  /// A quiet default, a calendar-like default, a loud default, and an off-by-default plugin.
  static let quiet = manifest("quiet")
  static let calendar = manifest("calendar", permissions: [.calendars, .notifications])
  static let loud = manifest("loud", category: .media, permissions: [.microphone, .calendars])
  static let optIn = manifest("optin", category: .system, isEnabledByDefault: false)
  static let all = [quiet, calendar, loud, optIn]
}

/// The pure decisions: presets, grouping, the first-run rule and the selection.
@MainActor
struct OnboardingLogicTests {
  private let all = OnboardingFixtures.all

  @Test func presetsFollowTheManifests() {
    func ids(_ preset: OnboardingPreset) -> Set<String> {
      Set(preset.enabledPlugins(among: all).map(\.rawValue))
    }
    #expect(ids(.defaults) == ["quiet", "calendar", "loud"])
    #expect(ids(.essentials) == ["quiet", "calendar"])
    #expect(ids(.minimal) == ["quiet"])
    #expect(ids(.everything) == ["quiet", "calendar", "loud", "optin"])
  }

  @Test func minimalIsInsideEssentialsInsideDefaults() {
    let manifests = all + [OnboardingFixtures.manifest("tap", permissions: [.accessibility])]
    let minimal = OnboardingPreset.minimal.enabledPlugins(among: manifests)
    let essentials = OnboardingPreset.essentials.enabledPlugins(among: manifests)
    let defaults = OnboardingPreset.defaults.enabledPlugins(among: manifests)
    let everything = OnboardingPreset.everything.enabledPlugins(among: manifests)
    #expect(minimal.isSubset(of: essentials))
    #expect(essentials.isSubset(of: defaults))
    #expect(defaults.isSubset(of: everything))
    #expect(!essentials.contains(PluginID("tap")))
  }

  @Test func everyPresetHasAnEnglishTitleAndSummary() {
    for preset in OnboardingPreset.allCases {
      #expect(!preset.title.isEmpty)
      #expect(!preset.summary.isEmpty)
    }
    for group in OnboardingGroup.allCases {
      #expect(!group.title.isEmpty)
    }
  }

  @Test func catalogGroupsLikeTheAppAndKeepsRegistrationOrder() {
    let groups: [PluginID: OnboardingGroup] = [
      PluginID("loud"): .everyday, PluginID("quiet"): .system,
    ]
    let catalog = OnboardingCatalog(manifests: all, groups: groups)
    // `calendar` and `optin` are not assigned, so their manifest category decides.
    #expect(catalog.sections.map(\.group) == [.everyday, .system])
    #expect(catalog.sections[0].rows.map(\.id.rawValue) == ["calendar", "loud"])
    #expect(catalog.sections[1].rows.map(\.id.rawValue) == ["quiet", "optin"])
    #expect(catalog.manifests.count == 4)
  }

  @Test func catalogOmitsEmptyGroupsAndOrdersGroupsFixed() {
    let catalog = OnboardingCatalog(
      manifests: [
        OnboardingFixtures.manifest("a", category: .system),
        OnboardingFixtures.manifest("b", category: .developer),
        OnboardingFixtures.manifest("c", category: .communication),
      ], groups: [:])
    #expect(catalog.sections.map(\.group) == [.everyday, .developer, .system])
  }

  @Test func rowListsPermissionsInStableOrder() {
    let row = OnboardingPluginRow(manifest: OnboardingFixtures.calendar)
    #expect(row.permissions == [.calendars, .notifications])
    #expect(OnboardingPluginRow(manifest: OnboardingFixtures.quiet).permissions.isEmpty)
  }

  @Test func fallbackGroupCoversEveryCategory() {
    for category in PluginCategory.allCases {
      #expect(OnboardingGroup.allCases.contains(.fallback(for: category)))
    }
  }

  @Test func selectionTogglesAndRecognizesPresets() {
    var selection = OnboardingSelection(
      enabled: OnboardingPreset.defaults.enabledPlugins(among: all))
    #expect(selection.matchingPreset(among: all) == .defaults)

    selection.apply(.minimal, among: all)
    #expect(selection.isEnabled(PluginID("quiet")))
    #expect(!selection.isEnabled(PluginID("loud")))
    #expect(selection.matchingPreset(among: all) == .minimal)

    selection.setEnabled(true, for: PluginID("optin"))
    #expect(selection.matchingPreset(among: all) == nil)
    selection.setEnabled(false, for: PluginID("optin"))
    #expect(selection.matchingPreset(among: all) == .minimal)
  }

  @Test func firstRunDecision() {
    #expect(OnboardingPolicy.shouldPresent(status: nil, hadStoredSettings: false))
    #expect(!OnboardingPolicy.shouldPresent(status: nil, hadStoredSettings: true))
    #expect(!OnboardingPolicy.shouldPresent(status: .completed, hadStoredSettings: false))
    #expect(!OnboardingPolicy.shouldPresent(status: .skipped, hadStoredSettings: false))
  }
}

/// How the stored settings decide whether it is the first run.
@MainActor
struct OnboardingSettingsTests {
  @Test func freshInstallNeedsOnboarding() {
    let settings = NotchSettings(store: InMemoryStore())
    #expect(!settings.hadStoredValues)
    #expect(settings.needsOnboarding)
  }

  @Test func settingsFromBeforeThisVersionDoNotForceIt() throws {
    let store = InMemoryStore()
    // What an older version stored: no `onboardingStatus` key at all.
    store.setData(
      Data(#"{"theme":"classicBlack","pluginOverrides":{"a":false}}"#.utf8), forKey: "core.settings"
    )
    let settings = NotchSettings(store: store)
    #expect(settings.hadStoredValues)
    #expect(settings.values.onboardingStatus == nil)
    #expect(!settings.needsOnboarding)
    #expect(settings.values.theme == .classicBlack)
  }

  @Test func completionIsStoredAndShowsOnce() {
    let store = InMemoryStore()
    let first = NotchSettings(store: store)
    first.values.onboardingStatus = .completed
    #expect(!first.needsOnboarding)

    let relaunched = NotchSettings(store: store)
    #expect(relaunched.values.onboardingStatus == .completed)
    #expect(!relaunched.needsOnboarding)
  }

  @Test func unknownStatusInStoredSettingsFallsBackToNil() {
    let store = InMemoryStore()
    store.setData(Data(#"{"onboardingStatus":"from-the-future"}"#.utf8), forKey: "core.settings")
    let settings = NotchSettings(store: store)
    #expect(settings.values.onboardingStatus == nil)
    #expect(!settings.needsOnboarding)
  }

  @Test func readingSettingsWritesNothing() {
    let store = InMemoryStore()
    _ = NotchSettings(store: store)
    #expect(store.storage.isEmpty)
  }
}

/// The controller over a real registry with fake plugins.
@MainActor
struct OnboardingControllerTests {
  private let store = InMemoryStore()
  private let log = OnboardingLog()
  private let hub: NotchRig

  init() {
    hub = NotchRig(store: store)
  }

  @Test func deferredRegistrationStartsNothing() throws {
    try registerManifests(deferred: true)
    #expect(log.created.isEmpty)
    #expect(log.started.isEmpty)
    #expect(hub.plugins.entries.allSatisfy { $0.state == .disabled })
  }

  @Test func skipKeepsDefaultsAndStartsOnlyDefaultPlugins() throws {
    try registerManifests(deferred: true)
    let controller = hub.makeOnboardingController()

    controller.skip()

    #expect(Set(log.started) == ["quiet", "calendar", "loud"])
    #expect(hub.settings.values.onboardingStatus == .skipped)
    #expect(hub.settings.values.pluginOverrides.isEmpty)
    #expect(!hub.settings.needsOnboarding)
  }

  @Test func doneAppliesChoiceWithoutEverCreatingDisabledPlugins() throws {
    try registerManifests(deferred: true)
    let controller = hub.makeOnboardingController()
    #expect(controller.activePreset == .defaults)

    controller.choose(.minimal)
    #expect(log.created.isEmpty)
    controller.finish()

    // `calendar` and `loud` were on by default and are off now; they were never created.
    #expect(log.created == ["quiet"])
    #expect(log.started == ["quiet"])
    #expect(log.stopped.isEmpty)
    #expect(hub.plugins.isEnabled(PluginID("quiet")))
    #expect(!hub.plugins.isEnabled(PluginID("calendar")))
    #expect(!hub.plugins.isEnabled(PluginID("loud")))
    #expect(hub.settings.values.onboardingStatus == .completed)
    // Only the real changes are stored.
    #expect(hub.settings.values.pluginOverrides == ["calendar": false, "loud": false])
  }

  @Test func everythingTurnsOnTheOptInPlugin() throws {
    try registerManifests(deferred: true)
    let controller = hub.makeOnboardingController()
    controller.choose(.everything)
    controller.finish()
    #expect(Set(log.started) == ["quiet", "calendar", "loud", "optin"])
  }

  @Test func individualToggleMakesAcustomSelection() throws {
    try registerManifests(deferred: true)
    let controller = hub.makeOnboardingController()
    controller.setEnabled(false, for: PluginID("loud"))
    #expect(controller.activePreset == .essentials)
    controller.setEnabled(false, for: PluginID("calendar"))
    #expect(controller.activePreset == .minimal)
    controller.setEnabled(true, for: PluginID("optin"))
    #expect(controller.activePreset == nil)
    controller.finish()
    #expect(Set(log.started) == ["quiet", "optin"])
  }

  @Test func nothingIsAppliedBeforeDone() throws {
    try registerManifests(deferred: true)
    let controller = hub.makeOnboardingController()
    controller.choose(.everything)
    #expect(store.storage.isEmpty)
    #expect(log.started.isEmpty)
  }

  @Test func finishingTwiceOrAfterSkipDoesNothingMore() throws {
    try registerManifests(deferred: true)
    let controller = hub.makeOnboardingController()
    controller.choose(.minimal)
    controller.finish()
    controller.skip()
    controller.choose(.everything)
    controller.finish()

    #expect(log.started == ["quiet"])
    #expect(hub.settings.values.onboardingStatus == .completed)
  }

  @Test func reopeningAppliesLiveAndStartsFromTheCurrentChoice() throws {
    try registerManifests(deferred: false)
    #expect(Set(log.started) == ["quiet", "calendar", "loud"])
    hub.plugins.setEnabled(false, for: PluginID("loud"))
    hub.settings.values.onboardingStatus = .completed

    let controller = hub.makeOnboardingController()
    #expect(controller.activePreset == .essentials)

    controller.choose(.minimal)
    controller.finish()

    #expect(log.stopped.contains("calendar"))
    #expect(hub.plugins.activePlugin(PluginID("calendar")) == nil)
    #expect(hub.plugins.activePlugin(PluginID("quiet")) != nil)
    #expect(hub.settings.values.onboardingStatus == .completed)
  }

  @Test func skippingWhenReopenedChangesNothingAndKeepsTheRecord() throws {
    try registerManifests(deferred: false)
    hub.settings.values.onboardingStatus = .completed
    let before = hub.settings.values

    let controller = hub.makeOnboardingController()
    controller.choose(.minimal)
    controller.skip()

    #expect(hub.settings.values == before)
    #expect(log.stopped.isEmpty)
  }

  @Test func resumeWithoutDeferralIsHarmless() throws {
    try registerManifests(deferred: false)
    let started = log.started
    hub.plugins.resumeActivation()
    #expect(log.started == started)
  }

  @Test func choicesMadeWhileDeferredAreStoredNotApplied() throws {
    try registerManifests(deferred: true)
    hub.plugins.setEnabled(false, for: PluginID("quiet"))
    #expect(log.created.isEmpty)
    hub.plugins.resumeActivation()
    #expect(Set(log.started) == ["calendar", "loud"])
  }

  @Test func usesGroupsTheAppProvided() throws {
    try registerManifests(deferred: true)
    hub.onboardingGroups = [PluginID("optin"): .developer]
    let catalog = hub.makeOnboardingController().catalog
    #expect(catalog.sections.map(\.group) == [.everyday, .media, .developer])
  }

  @Test func presenterRunsOnlyWhenSet() {
    var opened = 0
    hub.presentOnboarding()
    hub.onboardingPresenter = { opened += 1 }
    hub.presentOnboarding()
    #expect(opened == 1)
  }

  private func registerManifests(deferred: Bool) throws {
    if deferred { hub.plugins.deferActivation() }
    try hub.plugins.register(OnboardingFakePlugin<OnboardingQuietTag>.self) { [log] in
      OnboardingFakePlugin(log: log)
    }
    try hub.plugins.register(OnboardingFakePlugin<OnboardingCalendarTag>.self) { [log] in
      OnboardingFakePlugin(log: log)
    }
    try hub.plugins.register(OnboardingFakePlugin<OnboardingLoudTag>.self) { [log] in
      OnboardingFakePlugin(log: log)
    }
    try hub.plugins.register(OnboardingFakePlugin<OnboardingOptInTag>.self) { [log] in
      OnboardingFakePlugin(log: log)
    }
  }
}

@MainActor
struct OnboardingStaleSelectionTests {
  @Test func doneDoesNotUndoAToggleMadeMeanwhileInSettings() throws {
    let log = OnboardingLog()
    let hub = NotchRig(store: InMemoryStore())
    try hub.plugins.register(OnboardingFakePlugin<OnboardingQuietTag>.self) {
      OnboardingFakePlugin(log: log)
    }
    try hub.plugins.register(OnboardingFakePlugin<OnboardingCalendarTag>.self) {
      OnboardingFakePlugin(log: log)
    }
    let controller = hub.makeOnboardingController()

    hub.plugins.setEnabled(false, for: PluginID("quiet"))
    controller.setEnabled(false, for: PluginID("calendar"))
    controller.finish()

    #expect(!hub.plugins.isEnabled(PluginID("quiet")))
    #expect(!hub.plugins.isEnabled(PluginID("calendar")))
    #expect(hub.plugins.activePlugin(PluginID("quiet")) == nil)
  }
}
