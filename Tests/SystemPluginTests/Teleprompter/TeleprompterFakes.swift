import Foundation
import NotchPluginSDK
import NotchTestSupport
import Synchronization

@testable import PluginTeleprompter

/// Manually advanced clock: nothing sleeps for real and `uptime` only moves when a test says so.
@MainActor
final class TeleprompterTestClock {
  private struct Sleeper {
    let deadline: TimeInterval
    let continuation: CheckedContinuation<Void, any Error>
  }

  private let uptimeBox = Mutex<TimeInterval>(100)
  var uptime: TimeInterval { uptimeBox.withLock { $0 } }
  private var sleepers: [UUID: Sleeper] = [:]

  /// Tasks currently waiting on the clock.
  var sleeperCount: Int { sleepers.count }
  /// The seconds the one waiting task still has to wait.
  var nextWake: TimeInterval? { sleepers.values.map(\.deadline).min().map { $0 - uptime } }

  var clock: TeleprompterClock {
    TeleprompterClock(
      uptime: { self.uptimeBox.withLock { $0 } },
      sleep: { try await self.sleep($0) })
  }

  func advance(by interval: TimeInterval) async {
    await settle()
    let now = uptimeBox.withLock { value -> TimeInterval in
      value += interval
      return value
    }
    for (id, sleeper) in sleepers where sleeper.deadline <= now {
      sleepers[id] = nil
      sleeper.continuation.resume()
    }
    await settle()
  }

  /// Wakes every sleeper at once, before its time, as a sleep that ends early would.
  func wakeEarly() async {
    await settle()
    let all = sleepers
    sleepers.removeAll()
    for sleeper in all.values { sleeper.continuation.resume() }
    await settle()
  }

  /// Moves `uptime` without waking anyone, as when a sleeper wakes late or early.
  func jump(by interval: TimeInterval) {
    uptimeBox.withLock { $0 += interval }
  }

  func sleep(_ interval: TimeInterval) async throws {
    let id = UUID()
    let deadline = uptime + interval
    try await withTaskCancellationHandler {
      try Task.checkCancellation()
      try await withCheckedThrowingContinuation {
        sleepers[id] = Sleeper(deadline: deadline, continuation: $0)
      }
    } onCancel: {
      Task { @MainActor in
        self.sleepers.removeValue(forKey: id)?.continuation.resume(throwing: CancellationError())
      }
    }
  }
}

@MainActor
final class TeleprompterMemoryStore: TeleprompterScriptStore {
  var loaded: TeleprompterScriptLoad
  var saveFailure: TeleprompterScriptError?
  private(set) var saved: [String] = []

  init(text: String = "A script", notice: String? = nil) {
    loaded = TeleprompterScriptLoad(text: text, notice: notice)
  }

  func load() -> TeleprompterScriptLoad { loaded }

  func save(_ text: String) throws(TeleprompterScriptError) {
    if let saveFailure { throw saveFailure }
    saved.append(text)
  }
}

@MainActor
final class TeleprompterFakePanel: TeleprompterPanelPresenting {
  private(set) var isShown = false
  private(set) var showCount = 0
  private(set) var hideCount = 0
  /// False when there is no screen to show the panel on.
  var canShow = true

  func show(model: TeleprompterModel) -> Bool {
    showCount += 1
    isShown = canShow
    return canShow
  }

  func hide() {
    isShown = false
    hideCount += 1
  }
}

/// A host that keeps what the plugin registers, so tests can run its commands.
@MainActor
final class TeleprompterRecordingHost: PluginHost {
  private(set) var commands: [PluginCommand] = []
  private(set) var activityCount = 0

  func publish(_ activity: LiveActivity, from plugin: PluginID) { activityCount += 1 }
  func endActivity(key: String, from plugin: PluginID) {}
  func setCommands(_ commands: [PluginCommand], from plugin: PluginID) { self.commands = commands }

  func command(_ key: String) -> PluginCommand? { commands.first { $0.key == key } }
}
