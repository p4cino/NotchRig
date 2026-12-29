import Foundation
import NotchPluginSDK
import NotchTestSupport

@testable import PluginMeetingStatus

/// Records what the plugin publishes.
@MainActor
final class MeetingStatusFakeHost: PluginHost {
  private(set) var activities: [String: LiveActivity] = [:]
  private(set) var publishCount = 0
  private(set) var endCount = 0
  private(set) var commands: [PluginCommand] = []

  func publish(_ activity: LiveActivity, from plugin: PluginID) {
    publishCount += 1
    activities[activity.key] = activity
  }

  func endActivity(key: String, from plugin: PluginID) {
    endCount += 1
    activities.removeValue(forKey: key)
  }

  func setCommands(_ commands: [PluginCommand], from plugin: PluginID) {
    self.commands = commands
  }
}

/// A microphone and camera that the test turns on and off.
@MainActor
final class MeetingStatusFakeSource: MeetingSignalSource {
  private final class Observation: MeetingSignalObservation {
    private let onCancel: @MainActor () -> Void
    init(onCancel: @escaping @MainActor () -> Void) { self.onCancel = onCancel }
    func cancel() { onCancel() }
  }

  var snapshot = MeetingSignalSnapshot.idle
  private(set) var observeCount = 0
  private(set) var cancelCount = 0
  private var handler: (@MainActor (MeetingSignalEvent) -> Void)?

  var isObserving: Bool { handler != nil }

  func observe(_ onChange: @escaping @MainActor (MeetingSignalEvent) -> Void)
    -> any MeetingSignalObservation
  {
    observeCount += 1
    handler = onChange
    return Observation { [weak self] in
      guard let self, self.handler != nil else { return }
      self.cancelCount += 1
      self.handler = nil
    }
  }

  /// Changes the hardware and tells the plugin, as the system would.
  func set(microphone: Bool = false, camera: Bool = false, app: String? = nil) {
    snapshot = MeetingSignalSnapshot(
      isMicrophoneInUse: microphone, isCameraInUse: camera, appName: app)
    handler?(.hardwareChanged)
  }

  /// The Mac is about to sleep.
  func sleep() {
    handler?(.systemWillSleep)
  }

  /// The Mac woke up.
  func wake() {
    handler?(.systemDidWake)
  }
}

/// Dates in the tests: a fixed calendar, so the day boundaries do not depend on the Mac.
enum MeetingStatusTime {
  static let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
  }()

  static func date(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 12) -> Date {
    utc.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
  }
}

/// Time that only moves when the test says so.
@MainActor
final class MeetingStatusFakeClock {
  private struct Sleeper {
    let deadline: Date
    let continuation: CheckedContinuation<Void, any Error>
  }

  private(set) var now: Date
  private var sleepers: [UUID: Sleeper] = [:]

  var sleeperCount: Int { sleepers.count }

  init(now: Date = MeetingStatusTime.date(28, 10)) {
    self.now = now
  }

  var clock: MeetingStatusClock {
    MeetingStatusClock(
      now: { self.now },
      calendar: { MeetingStatusTime.utc },
      sleep: { try await self.sleep($0) }
    )
  }

  /// Jumps to a moment with nobody sleeping, before a test starts its first call.
  func setNow(_ date: Date) {
    now = date
  }

  func advance(by seconds: TimeInterval) async {
    await settle()
    now = now.addingTimeInterval(seconds)
    for (id, sleeper) in sleepers where sleeper.deadline <= now {
      sleepers[id] = nil
      sleeper.continuation.resume()
    }
    await settle()
  }

  private func sleep(_ interval: TimeInterval) async throws {
    let id = UUID()
    let deadline = now.addingTimeInterval(interval)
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
