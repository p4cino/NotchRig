import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Synchronization
import Testing

@testable import PluginNotchTerminal

struct NotchTerminalFakeDirectoryValidator: TerminalDirectoryValidator {
  var directories: Set<String> = ["/Users/tester", "/tmp"]
  var executables: Set<String> = ["/usr/bin/git", "/bin/echo", "/bin/zsh"]

  func isExistingDirectory(path: String) -> Bool {
    directories.contains(path)
  }

  func isExecutableRegularFile(path: String) -> Bool {
    executables.contains(path)
  }
}

final class NotchTerminalFakeProcessHandle: TerminalProcessHandle, Sendable {
  let outputSnapshots: AsyncStream<TerminalOutputSnapshot>
  private let snapshotContinuation: AsyncStream<TerminalOutputSnapshot>.Continuation
  private let completionStream: AsyncStream<TerminalProcessResult>
  private let completionContinuation: AsyncStream<TerminalProcessResult>.Continuation
  private let counters: Mutex<Counters>

  private struct Counters: Sendable {
    var cancelCalls = 0
    var killCalls = 0
    var finished = false
  }

  var cancelCalls: Int { counters.withLock { $0.cancelCalls } }
  var killCalls: Int { counters.withLock { $0.killCalls } }

  init() {
    let (snapshots, snapshotCont) = AsyncStream<TerminalOutputSnapshot>.makeStream(
      bufferingPolicy: .bufferingNewest(8))
    let (completion, completionCont) = AsyncStream<TerminalProcessResult>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    self.outputSnapshots = snapshots
    self.snapshotContinuation = snapshotCont
    self.completionStream = completion
    self.completionContinuation = completionCont
    self.counters = Mutex(Counters())
  }

  func emitSnapshot(_ output: String, wasTruncated: Bool = false) {
    snapshotContinuation.yield(TerminalOutputSnapshot(output: output, wasTruncated: wasTruncated))
  }

  func finish(_ result: TerminalProcessResult) {
    let shouldFinish = counters.withLock { c -> Bool in
      guard !c.finished else { return false }
      c.finished = true
      return true
    }
    guard shouldFinish else { return }
    snapshotContinuation.finish()
    completionContinuation.yield(result)
    completionContinuation.finish()
  }

  func waitForCompletion() async -> TerminalProcessResult {
    for await result in completionStream {
      return result
    }
    return TerminalProcessResult(
      exitCode: -1, output: "", wasTruncated: false, wasCancelled: true, timedOut: false)
  }

  func cancel() {
    counters.withLock { $0.cancelCalls += 1 }
  }

  func killImmediately() {
    counters.withLock { $0.killCalls += 1 }
  }
}

final class NotchTerminalFakeProcessRunner: TerminalProcessRunner, Sendable {
  private let state: Mutex<RunnerState>

  private struct RunnerState: Sendable {
    var launched: [TerminalProcessSpec] = []
    var handles: [NotchTerminalFakeProcessHandle] = []
    var launchError: TerminalLaunchError?
  }

  init() {
    self.state = Mutex(RunnerState())
  }

  var launchedSpecs: [TerminalProcessSpec] {
    state.withLock { $0.launched }
  }

  var lastHandle: NotchTerminalFakeProcessHandle? {
    state.withLock { $0.handles.last }
  }

  func setLaunchError(_ error: TerminalLaunchError?) {
    state.withLock { $0.launchError = error }
  }

  func launch(_ spec: TerminalProcessSpec) throws -> any TerminalProcessHandle {
    if let error = state.withLock({ $0.launchError }) {
      throw error
    }
    let handle = NotchTerminalFakeProcessHandle()
    state.withLock { s in
      s.launched.append(spec)
      s.handles.append(handle)
    }
    return handle
  }
}

@MainActor
final class NotchTerminalMemoryHistoryStore: TerminalHistoryStore {
  var initial = TerminalHistoryLoad(entries: [])
  private(set) var savedSnapshots: [[TerminalHistoryEntry]] = []
  var failsToSave = false

  struct SaveFailure: Error {}

  func load() -> TerminalHistoryLoad { initial }

  func save(_ entries: [TerminalHistoryEntry]) throws {
    if failsToSave { throw SaveFailure() }
    savedSnapshots.append(entries)
  }
}

@MainActor
final class NotchTerminalFakePasteboard: TerminalPasteboardWriter {
  private(set) var copied: [String] = []
  func copy(_ text: String) { copied.append(text) }
}

@MainActor
final class NotchTerminalFakePresenter: TerminalCommandPresenter {
  private(set) var presentCount = 0
  private(set) var dismissCount = 0
  private(set) var lastShellMode: Bool?
  private(set) var lastHideFromScreenCapture: Bool?
  private(set) var lastWorkingDirectory: String?
  private(set) var submitHandler: (@MainActor (String) -> String?)?

  func present(
    shellModeEnabled: Bool,
    hideFromScreenCapture: Bool,
    workingDirectory: String,
    submit: @escaping @MainActor (String) -> String?
  ) {
    presentCount += 1
    lastShellMode = shellModeEnabled
    lastHideFromScreenCapture = hideFromScreenCapture
    lastWorkingDirectory = workingDirectory
    submitHandler = submit
  }

  func dismiss() {
    dismissCount += 1
    submitHandler = nil
  }
}

@MainActor
final class NotchTerminalFixture {
  let clock = TestClock()
  let runner = NotchTerminalFakeProcessRunner()
  let historyStore = NotchTerminalMemoryHistoryStore()
  let pasteboard = NotchTerminalFakePasteboard()
  let presenter = NotchTerminalFakePresenter()
  var validator = NotchTerminalFakeDirectoryValidator()
  var hostEnv: [String: String] = [
    "HOME": "/Users/tester",
    "USER": "tester",
    "PATH": "/usr/bin:/bin",
    "LANG": "en_US.UTF-8",
    "TMPDIR": "/tmp",
    "SECRET_TOKEN": "should-never-leak",
  ]
  let hub = NotchHub(store: InMemoryStore())
  private var nextID = 1

  var id: PluginID { NotchTerminalPlugin.manifest.id }

  init() throws {
    try hub.plugins.register(NotchTerminalPlugin.self) { [self] in
      NotchTerminalPlugin(services: { [self] in
        TerminalServices(
          runner: runner,
          historyStore: historyStore,
          pasteboard: pasteboard,
          presenter: presenter,
          directoryValidator: validator,
          hostEnvironment: { [self] in hostEnv },
          now: { [clock] in clock.now },
          makeID: { [self] in makeID() },
          sleep: { [clock] in try await clock.sleep($0) }
        )
      })
    }
    hub.plugins.setEnabled(true, for: id)
  }

  func makeID() -> UUID {
    defer { nextID += 1 }
    return UUID(uuidString: String(format: "10000000-0000-0000-0000-%012d", nextID))!
  }

  func model() throws -> NotchTerminalModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? NotchTerminalPlugin)
    return try #require(plugin.model)
  }

  var commandKeys: [String] { hub.commands.search("").map(\.id.key).sorted() }
  var activities: [LiveActivity] { hub.activities.ranked.map(\.activity) }
}
