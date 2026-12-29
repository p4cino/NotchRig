import Foundation
import NotchTestSupport

@testable import PluginNotifications

@MainActor
final class NotificationsFakeIngestor: NotificationIngestor {
  private(set) var startCount = 0
  private(set) var stopCount = 0
  private(set) var isStarted = false
  private var callback: (@MainActor @Sendable (NotificationItem) -> Void)?

  func start(onNotification: @escaping @MainActor @Sendable (NotificationItem) -> Void) {
    startCount += 1
    isStarted = true
    callback = onNotification
  }

  func stop() {
    stopCount += 1
    isStarted = false
  }

  /// Emits even after `stop()` if a caller wants to verify late-callback guarding.
  func emit(_ item: NotificationItem) {
    callback?(item)
  }

  func clearCallback() {
    callback = nil
  }
}

@MainActor
final class NotificationsManualClock {
  private struct Sleeper {
    let deadline: Date
    let continuation: CheckedContinuation<Void, any Error>
  }

  private(set) var now = Date(timeIntervalSince1970: 1_767_000_000)
  private var sleepers: [UUID: Sleeper] = [:]

  var sleeperCount: Int { sleepers.count }

  var notificationClock: NotificationClock {
    NotificationClock(
      now: { self.now },
      sleep: { try await self.sleep($0) }
    )
  }

  func advance(by interval: TimeInterval) async {
    await settle()
    now = now.addingTimeInterval(interval)
    let ready = sleepers.filter { $0.value.deadline <= now }.map(\.key)
    for id in ready {
      sleepers.removeValue(forKey: id)?.continuation.resume()
    }
    await settle()
  }

  func sleep(_ interval: TimeInterval) async throws {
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
