import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import PluginMediaCore
import Synchronization
import Testing

@testable import PluginEqualizer

enum EqualizerTapEvent: Hashable {
  case makeBackend
  case createTap([UInt32])
  case readFormat
  case createAggregate
  case startIO
  case stopIO
  case destroyAggregate
  case destroyTap
  case callObserved
  case callCancelled
  case routeObserved
  case routeCancelled
  case exclusionsObserved
  case exclusionsCancelled
}

final class EqualizerTapRecorder: Sendable {
  enum Step {
    case createTap
    case readFormat
    case createAggregate
    case startIO
  }

  private struct State {
    var events: [EqualizerTapEvent] = []
    var failAt: Step?
    var failure: EqualizerError?
    var format = EqualizerTapFormat(sampleRate: 48_000, channelCount: 2)
  }

  private let state = Mutex(State())

  var events: [EqualizerTapEvent] { state.withLock { $0.events } }
  var teardownEvents: [EqualizerTapEvent] {
    events.filter { [.stopIO, .destroyAggregate, .destroyTap].contains($0) }
  }
  var backendsMade: Int { events.filter { $0 == .makeBackend }.count }

  func setFormat(_ format: EqualizerTapFormat) {
    state.withLock { $0.format = format }
  }

  func setFailure(at step: Step?, error: EqualizerError?) {
    state.withLock {
      $0.failAt = step
      $0.failure = error
    }
  }

  func record(_ event: EqualizerTapEvent) {
    state.withLock { $0.events.append(event) }
  }

  func clear() {
    state.withLock { $0.events.removeAll() }
  }

  func makeBackend() -> EqualizerFakeTapBackend {
    record(.makeBackend)
    return EqualizerFakeTapBackend(recorder: self)
  }

  fileprivate func checkFailure(_ step: Step) throws(EqualizerError) {
    let error: EqualizerError? = state.withLock {
      $0.failAt == step ? $0.failure : nil
    }
    if let error { throw error }
  }

  fileprivate var format: EqualizerTapFormat {
    state.withLock { $0.format }
  }
}

final class EqualizerFakeTapBackend: EqualizerTapBackend {
  private let recorder: EqualizerTapRecorder

  init(recorder: EqualizerTapRecorder) {
    self.recorder = recorder
  }

  func createGlobalTapExcludingSelf(additionalExcludedProcessObjectIDs: [UInt32])
    throws(EqualizerError)
  {
    recorder.record(.createTap(additionalExcludedProcessObjectIDs))
    try recorder.checkFailure(.createTap)
  }

  func readFormat() throws(EqualizerError) -> EqualizerTapFormat {
    recorder.record(.readFormat)
    try recorder.checkFailure(.readFormat)
    return recorder.format
  }

  func createAggregateDevice() throws(EqualizerError) {
    recorder.record(.createAggregate)
    try recorder.checkFailure(.createAggregate)
  }

  func startIO(dsp: EqualizerDSPState) throws(EqualizerError) {
    recorder.record(.startIO)
    try recorder.checkFailure(.startIO)
  }

  func stopIO() { recorder.record(.stopIO) }
  func destroyAggregateDevice() { recorder.record(.destroyAggregate) }
  func destroyTap() { recorder.record(.destroyTap) }
}

final class EqualizerFakeAccess: EqualizerCaptureAccess {
  private struct State {
    var calls = 0
    var continuations: [CheckedContinuation<Bool, Never>] = []
    var immediateAnswer: Bool?
  }

  private let state = Mutex(State())

  var calls: Int { state.withLock { $0.calls } }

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
      let current = $0.continuations
      $0.continuations.removeAll()
      return current
    }
    for continuation in pending {
      continuation.resume(returning: result)
    }
  }
}

@MainActor
final class EqualizerFakeObservation: EqualizerObservation {
  private let onCancel: @MainActor () -> Void
  private(set) var isCancelled = false

  init(onCancel: @escaping @MainActor () -> Void) {
    self.onCancel = onCancel
  }

  func cancel() {
    guard !isCancelled else { return }
    isCancelled = true
    onCancel()
  }
}

@MainActor
final class EqualizerFakeCallDetector: CallActivityDetector {
  var isCallActive = false
  private var handlers: [(EqualizerFakeObservation, @MainActor (Bool) -> Void)] = []
  private let recorder: EqualizerTapRecorder

  init(recorder: EqualizerTapRecorder) {
    self.recorder = recorder
  }

  var activeObservations: Int {
    handlers.filter { !$0.0.isCancelled }.count
  }

  func observe(_ onChange: @escaping @MainActor (Bool) -> Void) -> any EqualizerObservation {
    recorder.record(.callObserved)
    let observation = EqualizerFakeObservation { [recorder] in
      recorder.record(.callCancelled)
    }
    handlers.append((observation, onChange))
    return observation
  }

  func emit(_ active: Bool) {
    isCallActive = active
    for (observation, handler) in handlers where !observation.isCancelled {
      handler(active)
    }
  }
}

@MainActor
final class EqualizerFakeRouteObserver: EqualizerRouteObserver {
  private var handlers: [(EqualizerFakeObservation, @MainActor () -> Void)] = []
  private let recorder: EqualizerTapRecorder

  init(recorder: EqualizerTapRecorder) {
    self.recorder = recorder
  }

  var activeObservations: Int {
    handlers.filter { !$0.0.isCancelled }.count
  }

  func observe(_ onChange: @escaping @MainActor () -> Void) -> any EqualizerObservation {
    recorder.record(.routeObserved)
    let observation = EqualizerFakeObservation { [recorder] in
      recorder.record(.routeCancelled)
    }
    handlers.append((observation, onChange))
    return observation
  }

  func fire() {
    for (observation, handler) in handlers where !observation.isCancelled {
      handler()
    }
  }
}

@MainActor
final class EqualizerFakeOutputActivityObserver: EqualizerOutputActivityObserver {
  private var handlers: [(EqualizerFakeObservation, @MainActor (Bool) -> Void)] = []
  private let recorder: EqualizerTapRecorder

  init(recorder: EqualizerTapRecorder) {
    self.recorder = recorder
  }

  var activeObservations: Int {
    handlers.filter { !$0.0.isCancelled }.count
  }

  func observe(_ onChange: @escaping @MainActor (Bool) -> Void) -> any EqualizerObservation {
    let observation = EqualizerFakeObservation {}
    handlers.append((observation, onChange))
    return observation
  }

  /// Reports that the output device started or stopped playing.
  func report(isPlaying: Bool) {
    for (observation, handler) in handlers where !observation.isCancelled {
      handler(isPlaying)
    }
  }
}

@MainActor
final class EqualizerStubPlayer: MediaProvider {
  let source: MediaSource
  private var onChange: (@MainActor (MediaProviderState) -> Void)?

  init(id: String, name: String) {
    source = MediaSource(id: MediaSource.ID(id), name: name, systemImage: "music.note")
  }

  func start(onChange: @escaping @MainActor (MediaProviderState) -> Void) {
    self.onChange = onChange
  }

  func stop() { onChange = nil }
  func send(_ command: PlaybackCommand) async throws {}
}

@MainActor
final class EqualizerStubPlayerPlugin: NotchPlugin {
  static let manifest = PluginManifest(
    id: PluginID("test.equalizer-players"), name: "EQ Players", summary: "Test players.",
    category: .media, systemImage: "music.note")

  private let media: MediaCoordinator
  private let players: [EqualizerStubPlayer]

  init(media: MediaCoordinator, players: [EqualizerStubPlayer]) {
    self.media = media
    self.players = players
  }

  func start(context: PluginContext) {
    for player in players {
      media.attach(player, context: context)
    }
  }

  func stop() {
    for player in players {
      media.detach(player.source.id)
    }
  }
}

@MainActor
final class EqualizerFakeExcludedProcessObserver: EqualizerExcludedProcessObserver {
  private var handlers: [(EqualizerFakeObservation, @MainActor (Set<UInt32>) -> Void)] = []
  private let recorder: EqualizerTapRecorder

  init(recorder: EqualizerTapRecorder) {
    self.recorder = recorder
  }

  var activeObservations: Int {
    handlers.filter { !$0.0.isCancelled }.count
  }

  func observe(_ onChange: @escaping @MainActor (Set<UInt32>) -> Void)
    -> any EqualizerObservation
  {
    recorder.record(.exclusionsObserved)
    let observation = EqualizerFakeObservation { [recorder] in
      recorder.record(.exclusionsCancelled)
    }
    handlers.append((observation, onChange))
    return observation
  }

  func emit(_ ids: Set<UInt32>) {
    for (observation, handler) in handlers where !observation.isCancelled {
      handler(ids)
    }
  }
}

@MainActor
final class EqualizerFixture {
  let clock = TestClock()
  let store: InMemoryStore
  let hub: NotchHub
  let media: MediaCoordinator
  let recorder = EqualizerTapRecorder()
  let access = EqualizerFakeAccess()
  let calls: EqualizerFakeCallDetector
  let routes: EqualizerFakeRouteObserver
  let excludedProcesses: EqualizerFakeExcludedProcessObserver
  let outputActivity: EqualizerFakeOutputActivityObserver
  let spotify = EqualizerStubPlayer(id: "spotify", name: "Spotify")
  let appleMusic = EqualizerStubPlayer(id: "apple-music", name: "Apple Music")
  var openedURLs: [URL] = []
  let buildIdentity: String

  init(store: InMemoryStore = InMemoryStore(), buildIdentity: String = "build-1") {
    self.store = store
    self.buildIdentity = buildIdentity
    hub = NotchHub(store: store)
    media = MediaCoordinator(clock: clock.mediaClock) { _ in Data() }
    calls = EqualizerFakeCallDetector(recorder: recorder)
    routes = EqualizerFakeRouteObserver(recorder: recorder)
    excludedProcesses = EqualizerFakeExcludedProcessObserver(recorder: recorder)
    outputActivity = EqualizerFakeOutputActivityObserver(recorder: recorder)
  }

  var services: EqualizerServices {
    EqualizerServices(
      makeBackend: { [recorder] in recorder.makeBackend() },
      access: access,
      calls: calls,
      routes: routes,
      excludedProcesses: excludedProcesses,
      outputActivity: outputActivity,
      open: { [weak self] url in self?.openedURLs.append(url) },
      buildIdentity: buildIdentity
    )
  }

  func register(withPlayers: Bool = true) throws {
    if withPlayers {
      try hub.plugins.register(EqualizerStubPlayerPlugin.self) { [self] in
        EqualizerStubPlayerPlugin(media: media, players: [spotify, appleMusic])
      }
    }
    try hub.plugins.register(EqualizerPlugin.self) { [self] in
      EqualizerPlugin(media: media, services: services, clock: clock.mediaClock)
    }
    hub.plugins.setEnabled(true, for: EqualizerPlugin.manifest.id)
  }

  var plugin: EqualizerPlugin? {
    hub.plugins.activePlugin(EqualizerPlugin.manifest.id) as? EqualizerPlugin
  }

  var model: EqualizerModel {
    get throws { try #require(plugin?.model) }
  }

  func connect(answering result: Bool = true) async throws {
    let model = try model
    model.connect()
    await settle()
    access.resolve(result)
    await settle()
  }
}
