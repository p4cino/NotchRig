import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import PluginMediaCore
import Synchronization
import Testing

@testable import PluginAudioWaveform

/// The Core Audio steps, in the order the fakes see them.
enum TapEvent: Hashable {
  case makeBackend
  case createTap
  case readFormat
  case createAggregate
  case startIO
  case stopIO
  case destroyAggregate
  case destroyTap
  case routeObserved
  case routeCancelled
}

/// Records what the fakes were asked to do. Thread-safe, because a probe may run it elsewhere.
final class TapRecorder: Sendable {
  private struct State {
    var events: [TapEvent] = []
    var rings: [SampleRing] = []
    var failing: TapEvent?
    var format = TapFormat(sampleRate: 48_000, channelCount: 2)
    var isFloat = true
  }

  private let state = Mutex(State())

  var events: [TapEvent] { state.withLock { $0.events } }
  /// Teardown and rollback only: the steps that undo something.
  var teardown: [TapEvent] {
    events.filter { [.stopIO, .destroyAggregate, .destroyTap].contains($0) }
  }
  var backendsMade: Int { events.filter { $0 == .makeBackend }.count }
  var rings: [SampleRing] { state.withLock { $0.rings } }

  /// The step that throws.
  var failing: TapEvent? {
    get { state.withLock { $0.failing } }
    set { state.withLock { $0.failing = newValue } }
  }

  var isFloat: Bool {
    get { state.withLock { $0.isFloat } }
    set { state.withLock { $0.isFloat = newValue } }
  }

  func record(_ event: TapEvent) {
    state.withLock { $0.events.append(event) }
  }

  func clear() {
    state.withLock { $0.events = [] }
  }

  fileprivate func record(ring: SampleRing) {
    state.withLock { $0.rings.append(ring) }
  }

  func makeBackend() -> FakeBackend {
    record(.makeBackend)
    return FakeBackend(recorder: self)
  }
}

final class FakeBackend: ProcessTapBackend {
  private let recorder: TapRecorder

  init(recorder: TapRecorder) {
    self.recorder = recorder
  }

  func createTap() throws(ProcessTapError) {
    recorder.record(.createTap)
    if recorder.failing == .createTap { throw .createTapFailed(-1) }
  }

  func readFormat() throws(ProcessTapError) -> TapFormat {
    recorder.record(.readFormat)
    if recorder.failing == .readFormat || !recorder.isFloat { throw .unsupportedFormat }
    return TapFormat(sampleRate: 48_000, channelCount: 2)
  }

  func createAggregateDevice() throws(ProcessTapError) {
    recorder.record(.createAggregate)
    if recorder.failing == .createAggregate { throw .createAggregateFailed(-2) }
  }

  func startIO(into ring: SampleRing) throws(ProcessTapError) {
    recorder.record(.startIO)
    recorder.record(ring: ring)
    if recorder.failing == .startIO { throw .startFailed(-3) }
  }

  func stopIO() { recorder.record(.stopIO) }
  func destroyAggregateDevice() { recorder.record(.destroyAggregate) }
  func destroyTap() { recorder.record(.destroyTap) }
}

/// A Connect prompt the test answers by hand.
final class FakeAccess: AudioCaptureAccess {
  private struct State {
    var calls = 0
    var continuations: [CheckedContinuation<Bool, Never>] = []
    var immediateAnswer: Bool?
  }

  private let state = Mutex(State())

  var calls: Int { state.withLock { $0.calls } }

  /// Answers every prompt at once instead of waiting for `resolve`.
  var immediateAnswer: Bool? {
    get { state.withLock { $0.immediateAnswer } }
    set { state.withLock { $0.immediateAnswer = newValue } }
  }

  func promptForAccess() async -> Bool {
    let answer = state.withLock {
      $0.calls += 1
      return $0.immediateAnswer
    }
    if let answer { return answer }
    return await withCheckedContinuation { continuation in
      state.withLock { $0.continuations.append(continuation) }
    }
  }

  func resolve(_ result: Bool) {
    let pending = state.withLock {
      let pending = $0.continuations
      $0.continuations = []
      return pending
    }
    for continuation in pending {
      continuation.resume(returning: result)
    }
  }
}

@MainActor
final class FakeRoutes: OutputRouteObserver {
  private(set) var observeCount = 0
  private var handlers: [WaveformFakeObservation] = []
  private let recorder: TapRecorder

  init(recorder: TapRecorder) {
    self.recorder = recorder
  }

  var activeObservations: Int { handlers.filter { !$0.isCancelled }.count }

  func observe(_ onChange: @escaping @MainActor () -> Void) -> any CaptureObservation {
    observeCount += 1
    recorder.record(.routeObserved)
    let observation = WaveformFakeObservation(recorder: recorder, onChange: onChange)
    handlers.append(observation)
    return observation
  }

  /// A default-output change, as Core Audio would report it.
  func fire() {
    for handler in handlers where !handler.isCancelled {
      handler.onChange()
    }
  }
}

@MainActor
final class WaveformFakeObservation: CaptureObservation {
  private let recorder: TapRecorder
  let onChange: @MainActor () -> Void
  private(set) var isCancelled = false

  init(recorder: TapRecorder, onChange: @escaping @MainActor () -> Void) {
    self.recorder = recorder
    self.onChange = onChange
  }

  func cancel() {
    guard !isCancelled else { return }
    isCancelled = true
    recorder.record(.routeCancelled)
  }
}

@MainActor
final class URLLog {
  private(set) var urls: [URL] = []

  func append(_ url: URL) {
    urls.append(url)
  }
}

// MARK: Player

/// A player that the test can start and pause.
@MainActor
final class WaveformStubPlayer: MediaProvider {
  let source = MediaSource(id: MediaSource.ID("waveform-test"), name: "Player", systemImage: "play")
  private var onChange: (@MainActor (MediaProviderState) -> Void)?

  func start(onChange: @escaping @MainActor (MediaProviderState) -> Void) {
    self.onChange = onChange
  }

  func stop() {
    onChange = nil
  }

  func send(_ command: PlaybackCommand) async throws {}

  func emit(isPlaying: Bool, at date: Date) {
    let track = MediaTrack(id: "t", title: "Song", artist: "Band", duration: 200)
    onChange?(
      .loaded(
        PlaybackSnapshot(
          source: source.id, track: track, isPlaying: isPlaying, elapsed: 0, at: date)))
  }
}

@MainActor
final class WaveformStubPlayerPlugin: NotchPlugin {
  static let manifest = PluginManifest(
    id: PluginID("test.waveform-player"), name: "Player", summary: "Test player.",
    category: .media, systemImage: "play")

  private let media: MediaCoordinator
  private let player: WaveformStubPlayer

  init(media: MediaCoordinator, player: WaveformStubPlayer) {
    self.media = media
    self.player = player
  }

  func start(context: PluginContext) {
    media.attach(player, context: context)
  }

  func stop() {
    media.detach(player.source.id)
  }
}

// MARK: Fixture

/// The waveform plugin in a real hub, on top of fakes and a manually advanced clock.
@MainActor
final class WaveformFixture {
  let clock = TestClock()
  let store: InMemoryStore
  let hub: NotchRig
  let media: MediaCoordinator
  let recorder = TapRecorder()
  let access = FakeAccess()
  let routes: FakeRoutes
  let player = WaveformStubPlayer()
  let opened = URLLog()
  let buildIdentity: String

  init(store: InMemoryStore = InMemoryStore(), buildIdentity: String = "build-1") {
    self.buildIdentity = buildIdentity
    self.store = store
    hub = NotchRig(store: store)
    media = MediaCoordinator(clock: clock.mediaClock) { _ in Data() }
    routes = FakeRoutes(recorder: recorder)
  }

  var services: WaveformServices {
    WaveformServices(
      makeBackend: { [recorder] in recorder.makeBackend() },
      access: access,
      routes: routes,
      open: { [opened] in opened.append($0) },
      buildIdentity: buildIdentity)
  }

  /// Registers the waveform plugin, and a player plugin unless `withPlayer` is false.
  func register(withPlayer: Bool = true) throws {
    if withPlayer {
      try hub.plugins.register(WaveformStubPlayerPlugin.self) { [self] in
        WaveformStubPlayerPlugin(media: media, player: player)
      }
    }
    try hub.plugins.register(AudioWaveformPlugin.self) { [self] in
      AudioWaveformPlugin(media: media, services: services, clock: clock.mediaClock)
    }
    hub.plugins.setEnabled(true, for: AudioWaveformPlugin.manifest.id)
  }

  var plugin: AudioWaveformPlugin? {
    hub.plugins.activePlugin(AudioWaveformPlugin.manifest.id) as? AudioWaveformPlugin
  }

  var model: WaveformModel {
    get throws { try #require(plugin?.model) }
  }

  func play() async {
    player.emit(isPlaying: true, at: clock.now)
    await settle()
  }

  func pause() async {
    player.emit(isPlaying: false, at: clock.now)
    await settle()
  }

  /// Presses Connect and answers the prompt with `result`.
  func connect(answering result: Bool = true) async throws {
    let model = try model
    model.connect()
    await settle()
    access.resolve(result)
    await settle()
  }

  /// Connected, visible and playing: the tap exists.
  func capture() async throws -> WaveformModel {
    try register()
    let model = try model
    await play()
    try await connect()
    model.setVisible(true)
    await settle()
    return model
  }
}
