import Foundation
import NotchCore
import NotchPluginSDK
import Synchronization

@testable import PluginEyeBreak

@MainActor
final class EyeBreakFakeHost: PluginHost {
  var activities: [String: LiveActivity] = [:]
  var commands: [PluginCommand] = []

  func publish(_ activity: LiveActivity, from plugin: PluginID) {
    activities[activity.key] = activity
  }

  func endActivity(key: String, from plugin: PluginID) {
    activities.removeValue(forKey: key)
  }

  func setCommands(_ commands: [PluginCommand], from plugin: PluginID) {
    self.commands = commands
  }
}

@MainActor
final class EyeBreakFakeObserver: EyeBreakActivityObserver {
  private(set) var attachCount = 0
  private(set) var detachCount = 0
  private(set) var isAttached = false
  private var onEvent: (@MainActor @Sendable (EyeBreakEnvironmentEvent) -> Void)?

  func attach(onEvent: @escaping @MainActor @Sendable (EyeBreakEnvironmentEvent) -> Void) {
    attachCount += 1
    isAttached = true
    self.onEvent = onEvent
  }

  func detach() {
    detachCount += 1
    isAttached = false
    onEvent = nil
  }

  func emit(_ event: EyeBreakEnvironmentEvent) {
    onEvent?(event)
  }
}

/// Lets a test change the time zone while the clock's `calendar` closure stays `Sendable`.
final class EyeBreakCalendarBox: Sendable {
  private let storage: Mutex<Calendar>

  init(_ calendar: Calendar) {
    storage = Mutex(calendar)
  }

  var value: Calendar {
    get { storage.withLock { $0 } }
    set { storage.withLock { $0 = newValue } }
  }
}

@MainActor
final class EyeBreakFakeClock {
  private struct Sleeper {
    let deadline: Date
    let continuation: CheckedContinuation<Void, any Error>
  }

  private(set) var now: Date
  private let calendarBox: EyeBreakCalendarBox
  var calendar: Calendar {
    get { calendarBox.value }
    set { calendarBox.value = newValue }
  }
  private var sleepers: [UUID: Sleeper] = [:]

  var sleeperCount: Int { sleepers.count }

  init(
    now: Date,
    calendar: Calendar = {
      var cal = Calendar(identifier: .gregorian)
      cal.timeZone = TimeZone(identifier: "UTC")!
      return cal
    }()
  ) {
    self.now = now
    self.calendarBox = EyeBreakCalendarBox(calendar)
  }

  var clock: EyeBreakClock {
    EyeBreakClock(
      now: { self.now },
      calendar: { [calendarBox] in calendarBox.value },
      sleep: { try await self.sleep($0) }
    )
  }

  /// Moves the wall clock without waking sleepers, like a manual change or NTP step.
  func jump(to date: Date) {
    now = date
  }

  func advance(by seconds: TimeInterval) async {
    await EyeBreakTestSupport.settle()
    now = now.addingTimeInterval(seconds)
    let due = sleepers.filter { $0.value.deadline <= now }
    for (id, sleeper) in due {
      sleepers[id] = nil
      sleeper.continuation.resume()
    }
    await EyeBreakTestSupport.settle()
  }

  private func sleep(_ interval: TimeInterval) async throws {
    let id = UUID()
    let deadline = now.addingTimeInterval(interval)
    try await withTaskCancellationHandler {
      try Task.checkCancellation()
      try await withCheckedThrowingContinuation { continuation in
        sleepers[id] = Sleeper(deadline: deadline, continuation: continuation)
      }
    } onCancel: {
      Task { @MainActor in
        self.sleepers.removeValue(forKey: id)?.continuation.resume(throwing: CancellationError())
      }
    }
  }
}

enum EyeBreakTestSupport {
  @MainActor
  static func settle() async {
    for _ in 0..<20 { await Task.yield() }
    for _ in 0..<3 {
      try? await Task.sleep(for: .milliseconds(1))
      for _ in 0..<20 { await Task.yield() }
    }
  }
}
