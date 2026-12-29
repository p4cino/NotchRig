import Foundation
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import NotchCore

@MainActor
struct PluginRegistryTests {
  private let store = InMemoryStore()
  private let probe = Probe()
  private let hub: NotchHub
  private let probeID = ProbePlugin.manifest.id

  init() {
    hub = NotchHub(store: store)
  }

  private func registerProbe(in hub: NotchHub? = nil) throws {
    try (hub ?? self.hub).plugins.register(ProbePlugin.self) { [probe] in ProbePlugin(probe: probe)
    }
  }

  private var state: PluginRegistry.State? {
    hub.plugins.entries.first { $0.id == probeID }?.state
  }

  @Test func startsPluginThatIsEnabledByDefault() throws {
    try registerProbe()

    #expect(state == .active)
    #expect(hub.plugins.activePlugin(probeID) === probe.plugin)
    #expect(hub.activities.ranked.map(\.id.plugin) == [probeID])
    #expect(hub.commands.search("").map(\.id.plugin) == [probeID])
  }

  @Test func leavesOptInPluginOff() throws {
    var instancesCreated = 0
    try hub.plugins.register(OptInPlugin.self) {
      instancesCreated += 1
      return OptInPlugin()
    }

    #expect(instancesCreated == 0)
    #expect(hub.plugins.entries.map(\.state) == [.disabled])

    hub.plugins.setEnabled(true, for: OptInPlugin.manifest.id)

    #expect(instancesCreated == 1)
    #expect(hub.plugins.entries.map(\.state) == [.active])
  }

  @Test func rejectsDuplicateIdentifier() throws {
    try registerProbe()

    #expect(throws: PluginRegistry.RegistrationError.duplicateIdentifier(probeID)) {
      try registerProbe()
    }
    #expect(probe.instancesCreated == 1)
  }

  @Test func disablingLeavesNothingBehind() async throws {
    try registerProbe()
    await settle()

    hub.plugins.setEnabled(false, for: probeID)
    probe.context = nil
    await settle()

    #expect(state == .disabled)
    #expect(probe.stopCount == 1)
    #expect(probe.wasContextActiveInStop == true)
    #expect(probe.cancelledTasks == 1)
    #expect(probe.plugin == nil, "the instance must be released")
    #expect(hub.plugins.activePlugin(probeID) == nil)
    #expect(hub.activities.ranked.isEmpty)
    #expect(hub.commands.search("").isEmpty)
  }

  @Test func disabledPluginCannotReachHostThroughLeakedContext() async throws {
    try registerProbe()
    let context = try #require(probe.context)
    hub.plugins.setEnabled(false, for: probeID)

    var didRun = false
    context.publish(.stub("late"))
    context.setCommands([PluginCommand(key: "late", title: "Late", systemImage: "ant") {}])
    await context.run { didRun = true }.value

    #expect(!didRun)
    #expect(hub.activities.ranked.isEmpty)
    #expect(hub.commands.search("").isEmpty)
    #expect(throws: PluginContextError.inactive) {
      try context.setPreference(1, forKey: "late")
    }
  }

  @Test func togglingIsIdempotentAndCreatesFreshInstance() throws {
    try registerProbe()
    hub.plugins.setEnabled(true, for: probeID)
    #expect(probe.instancesCreated == 1)

    hub.plugins.setEnabled(false, for: probeID)
    hub.plugins.setEnabled(false, for: probeID)
    #expect(probe.stopCount == 1)

    hub.plugins.setEnabled(true, for: probeID)
    #expect(probe.instancesCreated == 2)
    #expect(state == .active)
  }

  @Test func remembersChoiceAcrossLaunchesWithoutCreatingDisabledPlugin() throws {
    try registerProbe()
    hub.plugins.setEnabled(false, for: probeID)
    #expect(probe.instancesCreated == 1)

    let relaunched = NotchHub(store: store)
    try registerProbe(in: relaunched)

    #expect(!relaunched.plugins.isEnabled(probeID))
    #expect(probe.instancesCreated == 1)
  }

  @Test func shutDownKeepsUserChoice() throws {
    try registerProbe()
    hub.plugins.shutDown()

    #expect(state == .disabled)
    #expect(probe.stopCount == 1)
    #expect(hub.plugins.isEnabled(probeID))
  }

  @Test func failedStartIsCleanedUpAndCanBeRetried() async throws {
    probe.shouldFailToStart = true
    try registerProbe()
    await settle()

    guard case .failed = state else {
      Issue.record("expected a failed state, got \(String(describing: state))")
      return
    }
    #expect(probe.stopCount == 0)
    #expect(hub.activities.ranked.isEmpty)
    #expect(hub.commands.search("").isEmpty)
    #expect(hub.plugins.isEnabled(probeID))

    probe.shouldFailToStart = false
    hub.plugins.setEnabled(true, for: probeID)
    #expect(state == .active)
  }

  @Test func indexedLookupsTrackRegistrationActivationAndDeactivation() throws {
    #expect(hub.plugins.manifest(of: probeID) == nil)
    #expect(hub.plugins.activePlugin(probeID) == nil)

    try registerProbe()
    try hub.plugins.register(OptInPlugin.self) { OptInPlugin() }
    let optInID = OptInPlugin.manifest.id

    #expect(hub.plugins.manifest(of: probeID) == ProbePlugin.manifest)
    #expect(hub.plugins.manifest(of: optInID) == OptInPlugin.manifest)
    #expect(hub.plugins.activePlugin(probeID) === probe.plugin)
    #expect(hub.plugins.activePlugin(optInID) == nil)

    hub.plugins.setEnabled(false, for: probeID)
    #expect(hub.plugins.manifest(of: probeID) == ProbePlugin.manifest)
    #expect(hub.plugins.activePlugin(probeID) == nil)

    hub.plugins.setEnabled(true, for: probeID)
    #expect(hub.plugins.activePlugin(probeID) === probe.plugin)
    #expect(hub.plugins.manifest(of: PluginID("test.unknown")) == nil)
  }

  @Test func activeFileDropReceiverIDsTracksLifecycleAndIgnoresNonReceivers() throws {
    let dropID = RegistryDropPlugin.manifest.id
    let control = RegistryDropControl()
    try registerProbe()
    try hub.plugins.register(RegistryDropPlugin.self) { RegistryDropPlugin(control: control) }

    #expect(hub.plugins.activeFileDropReceiverIDs == [dropID])

    hub.plugins.setEnabled(false, for: dropID)
    #expect(hub.plugins.activeFileDropReceiverIDs.isEmpty)

    control.shouldFail = true
    hub.plugins.setEnabled(true, for: dropID)
    #expect(hub.plugins.activeFileDropReceiverIDs.isEmpty)

    control.shouldFail = false
    hub.plugins.setEnabled(true, for: dropID)
    #expect(hub.plugins.activeFileDropReceiverIDs == [dropID])

    hub.plugins.shutDown()
    #expect(hub.plugins.activeFileDropReceiverIDs.isEmpty)
  }

  @Test func presentationFileDropFrameRespectsFocusAndPerDisplayHiddenPlugins() throws {
    let dropID = RegistryDropPlugin.manifest.id
    let control = RegistryDropControl()
    hub.host.displays = [DisplayHubDisplays.laptop, DisplayHubDisplays.studio]
    hub.host.pointer = DisplayHubDisplays.laptopPointer
    try hub.plugins.register(RegistryDropPlugin.self) { RegistryDropPlugin(control: control) }

    #expect(hub.presentation?.fileDropFrame != nil)

    hub.focusPolicy = FocusFilterPolicy(hiddenPlugins: [dropID])
    #expect(hub.presentation?.fileDropFrame == nil)

    hub.focusPolicy = .unrestricted
    #expect(hub.presentation?.fileDropFrame != nil)

    hub.settings.setConfiguration(
      DisplayConfiguration(hiddenPlugins: [dropID.rawValue]),
      forDisplay: DisplayHubDisplays.laptop.stableID)
    #expect(hub.presentation?.fileDropFrame == nil)

    hub.host.pointer = DisplayHubDisplays.studioPointer
    #expect(hub.presentation?.fileDropFrame != nil)
  }
}

@MainActor
private final class RegistryDropControl {
  var shouldFail = false
}

private final class RegistryDropPlugin: FileDropReceiver {
  struct StartFailure: Error {}

  static let manifest = PluginManifest(
    id: PluginID("test.registry-drop"),
    name: "Registry Drop",
    summary: "Tracks active file drop receiver IDs.",
    category: .system,
    systemImage: "ant"
  )

  private let control: RegistryDropControl

  init(control: RegistryDropControl) {
    self.control = control
  }

  func start(context: PluginContext) throws {
    if control.shouldFail {
      throw StartFailure()
    }
  }

  func stop() {}

  func receiveDroppedFiles(_ urls: [URL]) {}
}
