import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginAudioOutput

@MainActor
struct PluginAudioOutputTests {
  private let provider = FakeAudioOutputProvider(state: .typical)
  private let hub = NotchHub(store: InMemoryStore())
  private let id = AudioOutputPlugin.manifest.id

  init() throws {
    try hub.plugins.register(AudioOutputPlugin.self) { [provider] in
      AudioOutputPlugin(provider: provider)
    }
  }

  private func activeModel() throws -> AudioOutputModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? AudioOutputPlugin)
    return try #require(plugin.model)
  }

  private var commandTitles: [String] { hub.commands.search("").map(\.command.title) }

  private func commandID(_ device: AudioOutputDevice) -> ContributionID {
    ContributionID(plugin: id, key: "select.\(device.id)")
  }

  // MARK: Manifest and permissions

  @Test func manifestIsEnabledByDefaultAndDeclaresNoPermission() {
    let manifest = AudioOutputPlugin.manifest
    #expect(manifest.id == PluginID("dev.notchhub.audio-output"))
    #expect(manifest.isEnabledByDefault)
    #expect(manifest.permissions.isEmpty)
    #expect(manifest.shortName.count <= 6)
    #expect(manifest.category == .media)
  }

  // MARK: Start

  @Test func startReadsStateSubscribesOnceAndPublishesOneCommandPerOtherDevice() throws {
    let model = try activeModel()

    #expect(provider.observeCount == 1)
    #expect(provider.activeObservers == 1)
    #expect(provider.setCalls.isEmpty)
    #expect(model.state == .typical)
    #expect(
      commandTitles == [
        "Switch Output to Ada's AirPods Pro", "Switch Output to LG Monitor",
      ])
    #expect(hub.commands.search("").first?.command.systemImage == "headphones")
  }

  @Test func startPublishesNoLiveActivity() throws {
    _ = try activeModel()
    #expect(hub.activities.ranked.isEmpty)
  }

  @Test func commandsCarryTheSearchKeywords() throws {
    _ = try activeModel()
    let commands = hub.commands.search("").map(\.command)
    let monitor = try #require(commands.first { $0.title.contains("Monitor") })
    #expect(Set(monitor.keywords).isSuperset(of: ["output", "audio", "speaker", "headphones"]))
    #expect(monitor.keywords.contains("LG Monitor"))
    #expect(monitor.keywords.contains("HDMI"))
    #expect(monitor.systemImage == "display")
    #expect(hub.commands.search("hdmi").map(\.command.title) == ["Switch Output to LG Monitor"])
  }

  @Test func changeBetweenFirstReadAndSubscriptionIsNotMissed() throws {
    let device = FakeAudioOutputProvider(state: .typical)
    device.stateAtSubscription = AudioOutputState(
      devices: [.airPods, .monitor, .speakers], defaultID: AudioOutputDevice.airPods.id)
    let launched = NotchHub(store: InMemoryStore())
    try launched.plugins.register(AudioOutputPlugin.self) { AudioOutputPlugin(provider: device) }

    let model = try #require(
      (launched.plugins.activePlugin(id) as? AudioOutputPlugin)?.model)
    #expect(model.state.defaultID == AudioOutputDevice.airPods.id)
    #expect(
      launched.commands.search("").map(\.command.title) == [
        "Switch Output to LG Monitor", "Switch Output to MacBook Pro Speakers",
      ])
  }

  @Test func noDevicesOffersNothing() throws {
    let device = FakeAudioOutputProvider(state: .empty)
    let launched = NotchHub(store: InMemoryStore())
    try launched.plugins.register(AudioOutputPlugin.self) { AudioOutputPlugin(provider: device) }

    #expect(launched.commands.search("").isEmpty)
    #expect(launched.activities.ranked.isEmpty)
  }

  @Test func onlyTheCurrentDeviceOffersNothing() throws {
    let device = FakeAudioOutputProvider(
      state: AudioOutputState(devices: [.speakers], defaultID: AudioOutputDevice.speakers.id))
    let launched = NotchHub(store: InMemoryStore())
    try launched.plugins.register(AudioOutputPlugin.self) { AudioOutputPlugin(provider: device) }

    #expect(launched.commands.search("").isEmpty)
  }

  @Test func unknownDefaultOffersEveryDevice() throws {
    let device = FakeAudioOutputProvider(
      state: AudioOutputState(devices: [.airPods, .speakers], defaultID: nil))
    let launched = NotchHub(store: InMemoryStore())
    try launched.plugins.register(AudioOutputPlugin.self) { AudioOutputPlugin(provider: device) }

    #expect(launched.commands.search("").count == 2)
  }

  @Test func commandsAreCappedAtTen() throws {
    let many = (0..<14).map {
      AudioOutputDevice(id: "uid-\($0)", name: "Device \($0)", transport: .usb)
    }
    let device = FakeAudioOutputProvider(
      state: AudioOutputState(devices: many, defaultID: "uid-0"))
    let launched = NotchHub(store: InMemoryStore())
    try launched.plugins.register(AudioOutputPlugin.self) { AudioOutputPlugin(provider: device) }

    #expect(AudioOutputModel.maxCommands == 10)
    let titles = launched.commands.search("").map(\.command.title)
    #expect(titles.count == 10)
    #expect(!titles.contains("Switch Output to Device 0"), "the current device is not offered")
    #expect(titles.contains("Switch Output to Device 10"))
    #expect(!titles.contains("Switch Output to Device 11"))
  }

  // MARK: External changes

  @Test func externalDefaultChangeUpdatesStateAndCommandsAtOnce() throws {
    let model = try activeModel()
    provider.simulateExternalChange(
      AudioOutputState(
        devices: [.airPods, .monitor, .speakers], defaultID: AudioOutputDevice.airPods.id))

    #expect(model.state.defaultID == AudioOutputDevice.airPods.id)
    #expect(
      commandTitles == [
        "Switch Output to LG Monitor", "Switch Output to MacBook Pro Speakers",
      ])
    #expect(provider.setCalls.isEmpty)
  }

  @Test func deviceAddedAndRemovedUpdateTheList() throws {
    let model = try activeModel()
    var withDAC = AudioOutputState.typical
    withDAC.devices = [.airPods, .monitor, .speakers, .dac]
    provider.simulateExternalChange(withDAC)

    #expect(model.state.devices.count == 4)
    #expect(commandTitles.contains("Switch Output to USB DAC"))

    provider.simulateExternalChange(.typical)
    #expect(model.state.devices.count == 3)
    #expect(!commandTitles.contains("Switch Output to USB DAC"))
  }

  @Test func theCurrentDevicePlugOutMovesTheDefaultAndDropsItsCommand() throws {
    let model = try activeModel()
    provider.simulateExternalChange(
      AudioOutputState(
        devices: [.monitor, .speakers], defaultID: AudioOutputDevice.speakers.id))

    #expect(model.state.devices == [.monitor, .speakers])
    #expect(commandTitles == ["Switch Output to LG Monitor"])
  }

  @Test func eventWithEqualStateDoesNotTouchTheCommands() throws {
    let host = RecordingHost()
    let context = PluginContext(
      manifest: AudioOutputPlugin.manifest, host: host, store: InMemoryStore())
    let plugin = AudioOutputPlugin(provider: provider)
    plugin.start(context: context)
    #expect(host.setCommandsCalls == 1)

    provider.notify()
    provider.notify()
    #expect(host.setCommandsCalls == 1)

    provider.simulateExternalChange(
      AudioOutputState(
        devices: [.airPods, .monitor, .speakers], defaultID: AudioOutputDevice.monitor.id))
    #expect(host.setCommandsCalls == 2)
  }

  // MARK: Selecting

  @Test func selectCallsTheProviderOnceWithTheUIDAndReadsBack() throws {
    let model = try activeModel()
    model.select(AudioOutputDevice.airPods.id)

    #expect(provider.setCalls == [AudioOutputDevice.airPods.id])
    #expect(model.state.defaultID == AudioOutputDevice.airPods.id)
    #expect(model.lastError == nil)
    #expect(
      commandTitles == [
        "Switch Output to LG Monitor", "Switch Output to MacBook Pro Speakers",
      ])
  }

  @Test func commandPerformSwitches() throws {
    let model = try activeModel()
    #expect(hub.commands.perform(commandID(.monitor)))

    #expect(provider.setCalls == [AudioOutputDevice.monitor.id])
    #expect(model.state.defaultID == AudioOutputDevice.monitor.id)
  }

  @Test func failedSelectRecordsErrorKeepsRealStateAndLaterSuccessClearsIt() throws {
    let model = try activeModel()
    provider.failure = .failed(-50)
    model.select(AudioOutputDevice.airPods.id)

    #expect(model.lastError == .failed(-50))
    #expect(model.state == .typical)
    #expect(provider.setCalls == [AudioOutputDevice.airPods.id])

    provider.failure = nil
    model.select(AudioOutputDevice.airPods.id)

    #expect(model.lastError == nil)
    #expect(model.state.defaultID == AudioOutputDevice.airPods.id)
  }

  @Test func anErrorGoesAwayWhenTheDeviceListChanges() throws {
    let model = try activeModel()
    provider.failure = .failed(-50)
    model.select(AudioOutputDevice.airPods.id)
    #expect(model.lastError == .failed(-50))

    provider.simulateExternalChange(
      AudioOutputState(devices: [.monitor, .speakers], defaultID: AudioOutputDevice.speakers.id))
    #expect(model.lastError == nil)
  }

  @Test func vanishedDeviceReportsNotFoundAndRereadsTheList() throws {
    let model = try activeModel()
    // The device disappears without a notification having arrived yet.
    provider.simulateExternalChange(
      AudioOutputState(devices: [.monitor, .speakers], defaultID: AudioOutputDevice.speakers.id))
    model.select(AudioOutputDevice.airPods.id)

    #expect(model.lastError == .deviceNotFound)
    #expect(model.state.devices == [.monitor, .speakers])
  }

  @Test func errorTextsAreOneLine() {
    #expect(!AudioOutputError.deviceNotFound.message.contains("\n"))
    #expect(AudioOutputError.failed(-50).message.contains("-50"))
  }

  // MARK: Lifecycle

  @Test func disablingStopsEverything() throws {
    weak var released: AudioOutputModel?
    try {
      released = try activeModel()
    }()
    #expect(provider.activeObservers == 1)
    #expect(!commandTitles.isEmpty)

    hub.plugins.setEnabled(false, for: id)

    #expect(provider.activeObservers == 0)
    #expect(provider.cancelledObservations == 1)
    #expect(released == nil, "the model must be released")
    #expect(commandTitles.isEmpty)
    #expect(hub.activities.ranked.isEmpty)

    provider.simulateExternalChange(.empty)
    provider.simulateExternalChange(.typical)
    #expect(commandTitles.isEmpty)
    #expect(provider.setCalls.isEmpty)
  }

  @Test func stoppedModelIgnoresLateCallsAndChangesNothing() throws {
    let model = try activeModel()
    hub.plugins.setEnabled(false, for: id)
    let reads = provider.readCount

    model.select(AudioOutputDevice.airPods.id)
    model.refresh()
    provider.simulateExternalChange(.empty)

    #expect(provider.setCalls.isEmpty)
    #expect(provider.readCount == reads)
    #expect(model.state == .typical)
    #expect(commandTitles.isEmpty)
  }

  @Test func shutDownIsIdempotent() throws {
    let model = try activeModel()
    model.shutDown()
    model.shutDown()

    #expect(provider.cancelledObservations == 1)
    model.select(AudioOutputDevice.airPods.id)
    #expect(provider.setCalls.isEmpty)
  }

  @Test func aDisabledPluginHoldsNoObservation() throws {
    let store = InMemoryStore()
    let first = NotchHub(store: store)
    try first.plugins.register(AudioOutputPlugin.self) { [provider] in
      AudioOutputPlugin(provider: provider)
    }
    first.plugins.setEnabled(false, for: id)

    let device = FakeAudioOutputProvider(state: .typical)
    let relaunched = NotchHub(store: store)
    try relaunched.plugins.register(AudioOutputPlugin.self) { AudioOutputPlugin(provider: device) }

    #expect(!relaunched.plugins.isEnabled(id))
    #expect(device.observeCount == 0)
    #expect(device.readCount == 0)
    #expect(device.activeObservers == 0)
    #expect(relaunched.commands.search("").isEmpty)
  }

  @Test func reEnablingCreatesFreshModelAndResubscribes() throws {
    let first = try activeModel()
    hub.plugins.setEnabled(false, for: id)
    hub.plugins.setEnabled(true, for: id)

    let second = try activeModel()
    #expect(first !== second)
    #expect(provider.activeObservers == 1)
    #expect(provider.observeCount == 2)
    #expect(commandTitles.count == 2)
  }
}

/// Counts what the plugin publishes. The tests only need the context to reach a host.
@MainActor
private final class RecordingHost: PluginHost {
  private(set) var setCommandsCalls = 0
  private(set) var activitiesPublished = 0

  func publish(_ activity: LiveActivity, from plugin: PluginID) { activitiesPublished += 1 }
  func endActivity(key: String, from plugin: PluginID) {}
  func setCommands(_ commands: [PluginCommand], from plugin: PluginID) { setCommandsCalls += 1 }
}

struct AudioOutputTransportTests {
  @Test(
    arguments: [
      ("bltn", AudioOutputTransport.builtIn),
      ("blue", .bluetooth),
      ("blea", .bluetooth),
      ("usb ", .usb),
      ("hdmi", .hdmi),
      ("dprt", .hdmi),
      ("airp", .airPlay),
      ("virt", .virtual),
      ("grup", .other),
      ("thun", .other),
      ("1394", .other),
      ("pci ", .other),
    ])
  func transportTypeMapsToTransport(code: String, expected: AudioOutputTransport) {
    let raw = code.utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    #expect(AudioOutputTransport(transportType: raw) == expected)
  }

  @Test func unknownTransportTypeIsOther() {
    #expect(AudioOutputTransport(transportType: 0) == .other)
    #expect(AudioOutputTransport(transportType: .max) == .other)
  }

  @Test func everyTransportHasATitleAndSymbol() {
    let all: [AudioOutputTransport] = [
      .builtIn, .bluetooth, .usb, .hdmi, .airPlay, .virtual, .other,
    ]
    for transport in all {
      #expect(!transport.title.isEmpty)
      #expect(!transport.systemImage.isEmpty)
    }
    #expect(AudioOutputTransport.builtIn.title == "Built-in")
    #expect(AudioOutputTransport.bluetooth.systemImage == "headphones")
    #expect(AudioOutputTransport.airPlay.systemImage == "airplayaudio")
  }

  @Test func hiddenAndPrivateDevicesAreNotListable() {
    #expect(AudioOutputDevice.isListable(uid: "BuiltInSpeakerDevice", isHidden: false))
    #expect(!AudioOutputDevice.isListable(uid: "BuiltInSpeakerDevice", isHidden: true))
    #expect(!AudioOutputDevice.isListable(uid: "dev.notchhub.waveform.tap-1", isHidden: false))
    #expect(AudioOutputDevice.isListable(uid: "com.example.dev.notchhub.", isHidden: false))
  }
}
