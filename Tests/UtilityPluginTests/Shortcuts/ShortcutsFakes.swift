import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Synchronization
import Testing

@testable import PluginShortcuts

actor ShortcutsFakeRunnerState {
  var listResult: Result<[String], any Error> = .success([])
  var runResult: ShortcutsRunResult = .succeeded(output: "")
  var holdsList = false
  var holdsRun = false

  private(set) var listCallCount = 0
  private(set) var runCalls: [String] = []
  private var listContinuation: CheckedContinuation<[String], any Error>?
  private var runContinuation: CheckedContinuation<ShortcutsRunResult, any Error>?

  func setListResult(_ result: Result<[String], any Error>) { listResult = result }
  func setRunResult(_ result: ShortcutsRunResult) { runResult = result }
  func setHoldsList(_ holds: Bool) { holdsList = holds }
  func setHoldsRun(_ holds: Bool) { holdsRun = holds }

  func listShortcuts() async throws -> [String] {
    listCallCount += 1
    if holdsList {
      return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { listContinuation = $0 }
      } onCancel: {
        Task { await self.cancelHeldList() }
      }
    }
    return try listResult.get()
  }

  func runShortcut(named name: ValidatedShortcutName) async throws -> ShortcutsRunResult {
    runCalls.append(name.value)
    if holdsRun {
      return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { runContinuation = $0 }
      } onCancel: {
        Task { await self.cancelHeldRun() }
      }
    }
    return runResult
  }

  func finishList(with names: [String]) {
    listContinuation?.resume(returning: names)
    listContinuation = nil
  }

  func finishRun(with result: ShortcutsRunResult) {
    runContinuation?.resume(returning: result)
    runContinuation = nil
  }

  func cancelHeldListAsListError() {
    listContinuation?.resume(throwing: ShortcutsListError.cancelled)
    listContinuation = nil
  }

  private func cancelHeldList() {
    listContinuation?.resume(throwing: CancellationError())
    listContinuation = nil
  }

  private func cancelHeldRun() {
    runContinuation?.resume(returning: .cancelled)
    runContinuation = nil
  }
}

final class ShortcutsFakeRunner: ShortcutsRunner, Sendable {
  let state: ShortcutsFakeRunnerState
  private let cancelCounter = Mutex(0)

  var cancelAllCallCount: Int {
    cancelCounter.withLock { $0 }
  }

  init(state: ShortcutsFakeRunnerState) {
    self.state = state
  }

  func listShortcuts() async throws -> [String] {
    try await state.listShortcuts()
  }

  func runShortcut(named name: ValidatedShortcutName) async throws -> ShortcutsRunResult {
    try await state.runShortcut(named: name)
  }

  func cancelAll() {
    cancelCounter.withLock { $0 += 1 }
  }
}

@MainActor
final class ShortcutsFixture {
  let store = InMemoryStore()
  let runnerState = ShortcutsFakeRunnerState()
  let runner: ShortcutsFakeRunner
  let hub: NotchRig

  var id: PluginID { ShortcutsPlugin.manifest.id }

  init(prepareStore: (InMemoryStore) throws -> Void = { _ in }) throws {
    try prepareStore(store)
    hub = NotchRig(store: store)
    runner = ShortcutsFakeRunner(state: runnerState)
    try hub.plugins.register(ShortcutsPlugin.self) { [self] in
      ShortcutsPlugin(runner: { [self] in runner })
    }
    hub.plugins.setEnabled(true, for: id)
  }

  func model() throws -> ShortcutsModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? ShortcutsPlugin)
    return try #require(plugin.model)
  }

  var commandKeys: [String] {
    hub.commands.search("").map(\.id.key).sorted()
  }

  var activities: [LiveActivity] {
    hub.activities.ranked.map(\.activity)
  }

  func awaitIdle() async {
    for _ in 0..<25 {
      await Task.yield()
    }
  }
}
