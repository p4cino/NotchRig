import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Synchronization
import Testing

@testable import PluginPerAppAudio

enum PerAppAudioTapEvent: Hashable {
  case makeBackend
  case createTap([UInt32])
  case readFormat
  case createAggregate
  case startIO
  case stopIO
  case destroyAggregate
  case destroyTap
  case processesObserved
  case processesCancelled
  case routeObserved
  case routeCancelled
}

final class PerAppAudioTapRecorder: Sendable {
  private struct State {
    var events: [PerAppAudioTapEvent] = []
    var gainStates: [PerAppAudioGainState] = []
    var failing: PerAppAudioError?
    var failAt: PerAppAudioTapStep?
  }

  enum PerAppAudioTapStep {
    case createTap
    case readFormat
    case createAggregate
    case startIO
  }

  private let state = Mutex(State())

  var events: [PerAppAudioTapEvent] { state.withLock { $0.events } }
  var teardownEvents: [PerAppAudioTapEvent] {
    events.filter { [.stopIO, .destroyAggregate, .destroyTap].contains($0) }
  }
  var backendsMade: Int { events.filter { $0 == .makeBackend }.count }
  var gainStates: [PerAppAudioGainState] { state.withLock { $0.gainStates } }

  func setFailure(at step: PerAppAudioTapStep?, error: PerAppAudioError?) {
    state.withLock {
      $0.failAt = step
      $0.failing = error
    }
  }

  func record(_ event: PerAppAudioTapEvent) {
    state.withLock { $0.events.append(event) }
  }

  func recordGainState(_ gainState: PerAppAudioGainState) {
    state.withLock { $0.gainStates.append(gainState) }
  }

  func clear() {
    state.withLock {
      $0.events.removeAll()
      $0.gainStates.removeAll()
    }
  }

  func makeBackend() -> PerAppAudioFakeTapBackend {
    record(.makeBackend)
    return PerAppAudioFakeTapBackend(recorder: self)
  }

  fileprivate func checkFailure(_ step: PerAppAudioTapStep) throws(PerAppAudioError) {
    let error: PerAppAudioError? = state.withLock {
      $0.failAt == step ? $0.failing : nil
    }
    if let error { throw error }
  }
}

final class PerAppAudioFakeTapBackend: PerAppAudioTapBackend {
  private let recorder: PerAppAudioTapRecorder

  init(recorder: PerAppAudioTapRecorder) {
    self.recorder = recorder
  }

  func createTap(processObjectIDs: [UInt32]) throws(PerAppAudioError) {
    recorder.record(.createTap(processObjectIDs))
    try recorder.checkFailure(.createTap)
  }

  func readFormat() throws(PerAppAudioError) -> PerAppAudioTapFormat {
    recorder.record(.readFormat)
    try recorder.checkFailure(.readFormat)
    return PerAppAudioTapFormat(sampleRate: 48_000, channelCount: 2)
  }

  func createAggregateDevice() throws(PerAppAudioError) {
    recorder.record(.createAggregate)
    try recorder.checkFailure(.createAggregate)
  }

  func startIO(gainState: PerAppAudioGainState) throws(PerAppAudioError) {
    recorder.record(.startIO)
    recorder.recordGainState(gainState)
    try recorder.checkFailure(.startIO)
  }

  func stopIO() { recorder.record(.stopIO) }
  func destroyAggregateDevice() { recorder.record(.destroyAggregate) }
  func destroyTap() { recorder.record(.destroyTap) }
}

final class PerAppAudioFakeAccess: PerAppAudioCaptureAccess {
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
final class PerAppAudioFakeObservation: PerAppAudioObservation {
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
final class PerAppAudioFakeProcessObserver: PerAppAudioProcessObserver {
  var processes: [AudioProcessInfo] = []
  private var handlers: [(PerAppAudioFakeObservation, @MainActor ([AudioProcessInfo]) -> Void)] = []
  private let recorder: PerAppAudioTapRecorder

  init(recorder: PerAppAudioTapRecorder) {
    self.recorder = recorder
  }

  var activeObservations: Int {
    handlers.filter { !$0.0.isCancelled }.count
  }

  func currentProcesses() -> [AudioProcessInfo] {
    processes
  }

  func observe(_ onChange: @escaping @MainActor ([AudioProcessInfo]) -> Void)
    -> any PerAppAudioObservation
  {
    recorder.record(.processesObserved)
    let observation = PerAppAudioFakeObservation { [recorder] in
      recorder.record(.processesCancelled)
    }
    handlers.append((observation, onChange))
    return observation
  }

  func emit(_ updated: [AudioProcessInfo]) {
    processes = updated
    for (observation, handler) in handlers where !observation.isCancelled {
      handler(updated)
    }
  }
}

@MainActor
final class PerAppAudioFakeRouteObserver: PerAppAudioRouteObserver {
  private var handlers: [(PerAppAudioFakeObservation, @MainActor () -> Void)] = []
  private let recorder: PerAppAudioTapRecorder

  init(recorder: PerAppAudioTapRecorder) {
    self.recorder = recorder
  }

  var activeObservations: Int {
    handlers.filter { !$0.0.isCancelled }.count
  }

  func observe(_ onChange: @escaping @MainActor () -> Void) -> any PerAppAudioObservation {
    recorder.record(.routeObserved)
    let observation = PerAppAudioFakeObservation { [recorder] in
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

final class PerAppAudioFakeExclusionPublisher: PerAppAudioTapExclusionPublisher {
  var published: [Set<UInt32>] = []
  var stopped = false

  func publish(excludedProcessObjectIDs: Set<UInt32>) {
    published.append(excludedProcessObjectIDs)
  }

  func stop() {
    stopped = true
    if let last = published.last, !last.isEmpty {
      published.append([])
    }
  }
}

@MainActor
final class PerAppAudioFixture {
  let clock = TestClock()
  let store: InMemoryStore
  let hub: NotchHub
  let recorder = PerAppAudioTapRecorder()
  let access = PerAppAudioFakeAccess()
  let processes: PerAppAudioFakeProcessObserver
  let routes: PerAppAudioFakeRouteObserver
  let exclusions = PerAppAudioFakeExclusionPublisher()
  var openedURLs: [URL] = []
  let buildIdentity: String

  init(store: InMemoryStore = InMemoryStore(), buildIdentity: String = "build-1") {
    self.store = store
    self.buildIdentity = buildIdentity
    hub = NotchHub(store: store)
    processes = PerAppAudioFakeProcessObserver(recorder: recorder)
    routes = PerAppAudioFakeRouteObserver(recorder: recorder)
  }

  var services: PerAppAudioServices {
    PerAppAudioServices(
      makeBackend: { [recorder] in recorder.makeBackend() },
      access: access,
      processes: processes,
      routes: routes,
      exclusions: exclusions,
      open: { [weak self] url in self?.openedURLs.append(url) },
      buildIdentity: buildIdentity
    )
  }

  func register() throws {
    let testClock = PerAppAudioClock(
      now: { [clock] in clock.now },
      sleep: { [clock] duration in try await clock.sleep(duration) }
    )
    try hub.plugins.register(PerAppAudioPlugin.self) { [self] in
      PerAppAudioPlugin(services: services, clock: testClock)
    }
    hub.plugins.setEnabled(true, for: PerAppAudioPlugin.manifest.id)
  }

  var plugin: PerAppAudioPlugin? {
    hub.plugins.activePlugin(PerAppAudioPlugin.manifest.id) as? PerAppAudioPlugin
  }

  var model: PerAppAudioModel {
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
