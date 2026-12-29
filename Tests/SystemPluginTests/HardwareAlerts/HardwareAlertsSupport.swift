import Foundation
import NotchPluginSDK
import NotchTestSupport

@testable import PluginHardwareAlerts

/// Scripts hardware events. It never touches IOKit.
@MainActor
final class FakeHardwareEventSource: HardwareEventSource {
  private(set) var startCalls: [HardwareWatch] = []
  private(set) var stopCount = 0
  private(set) var readCount = 0
  private(set) var isObserving = false
  private var handler: (@MainActor (HardwareEvent) -> Void)?
  /// The handler of the latest `start`, kept even after `stop` to simulate a late callback.
  private var lastHandler: (@MainActor (HardwareEvent) -> Void)?

  var charger: ChargerReading?
  /// Delivered as `.usbPresent` while `start` runs, when USB is watched.
  var attached: [USBLink] = []

  func start(watching: HardwareWatch, handler: @escaping @MainActor (HardwareEvent) -> Void) {
    self.handler = nil
    startCalls.append(watching)
    isObserving = !watching.isEmpty
    self.handler = handler
    lastHandler = handler
    if watching.contains(.usb) {
      for link in attached {
        handler(.usbPresent(link))
      }
    }
  }

  func stop() {
    stopCount += 1
    isObserving = false
    self.handler = nil
  }

  func readCharger() -> ChargerReading? {
    readCount += 1
    return charger
  }

  /// Delivers like the real source: only while observing.
  func emit(_ event: HardwareEvent) {
    handler?(event)
  }

  /// A callback that still reaches the handler captured before `stop()`.
  func emitLate(_ event: HardwareEvent) {
    lastHandler?(event)
  }
}

/// A clock that only moves when a test advances it.
@MainActor
final class ManualAlertClock {
  private struct Sleeper {
    let deadline: Date
    let continuation: CheckedContinuation<Void, any Error>
  }

  private(set) var now = Date(timeIntervalSinceReferenceDate: 1_000_000)
  private var sleepers: [UUID: Sleeper] = [:]

  /// Tasks currently waiting on the clock.
  var sleeperCount: Int { sleepers.count }

  var alertClock: AlertClock {
    AlertClock(now: { self.now }, sleep: { try await self.sleep($0) })
  }

  func advance(by interval: TimeInterval) async {
    await settle()
    now += interval
    for (id, sleeper) in sleepers where sleeper.deadline <= now {
      sleepers[id] = nil
      sleeper.continuation.resume()
    }
    await settle()
  }

  func sleep(_ interval: TimeInterval) async throws {
    let id = UUID()
    let deadline = now + interval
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

/// Records what the plugin asks of the host.
@MainActor
final class RecordingPluginHost: PluginHost {
  private(set) var published: [LiveActivity] = []
  private(set) var endedKeys: [String] = []
  private(set) var commandSets: [[PluginCommand]] = []
  private(set) var activities: [String: LiveActivity] = [:]

  var currentActivity: LiveActivity? { activities["alert"] }
  var currentCommandKeys: [String] { (commandSets.last ?? []).map(\.key) }

  func publish(_ activity: LiveActivity, from plugin: PluginID) {
    published.append(activity)
    activities[activity.key] = activity
  }

  func endActivity(key: String, from plugin: PluginID) {
    endedKeys.append(key)
    activities[key] = nil
  }

  func setCommands(_ commands: [PluginCommand], from plugin: PluginID) {
    commandSets.append(commands)
  }

  func performCommand(_ key: String) {
    (commandSets.last ?? []).first { $0.key == key }?.perform()
  }
}

enum Fixture {
  static func usb(
    _ entryID: UInt64,
    speed: USBSpeed,
    vendor: Int = 0x05AC,
    product: Int = 0x1234,
    name: String = "Portable SSD",
    isHub: Bool = false
  ) -> USBLink {
    USBLink(
      entryID: entryID, vendorID: vendor, productID: product, name: name, speed: speed,
      isHub: isHub)
  }

  /// A 30 W adapter that the load outruns: the battery supplies 12 W.
  static let underpowered = ChargerReading(
    isExternalConnected: true, ratedWatts: 30, batteryPowerWatts: -12, systemPowerInWatts: 29,
    isFullyCharged: false)

  static let healthy = ChargerReading(
    isExternalConnected: true, ratedWatts: 30, batteryPowerWatts: 8, systemPowerInWatts: 29,
    isFullyCharged: false)

  static let unplugged = ChargerReading(
    isExternalConnected: false, ratedWatts: nil, batteryPowerWatts: -9, systemPowerInWatts: nil,
    isFullyCharged: false)
}
