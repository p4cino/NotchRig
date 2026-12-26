import Foundation

@testable import PluginBluetoothBattery

extension BluetoothPeripheral {
  static let mouse = BluetoothPeripheral(
    address: "aa-bb-cc-dd-ee-01", name: "Magic Mouse", kind: .mouse)
  static let keyboard = BluetoothPeripheral(
    address: "aa-bb-cc-dd-ee-02", name: "Magic Keyboard", kind: .keyboard)
  static let airPods = BluetoothPeripheral(
    address: "aa-bb-cc-dd-ee-03", name: "AirPods Pro", kind: .headphones)
  static let trackpad = BluetoothPeripheral(
    address: "aa-bb-cc-dd-ee-04", name: "Magic Trackpad", kind: .trackpad)
}

/// A scripted Bluetooth stack. It delivers events even after `cancel()`, so tests can prove that the
/// model, not the fake, is what drops late events.
@MainActor
final class FakeBluetoothSource: BluetoothSource {
  @MainActor
  final class Observation: BluetoothObservation {
    private(set) var cancelCount = 0
    var isCancelled: Bool { cancelCount > 0 }

    func cancel() {
      cancelCount += 1
    }
  }

  var access: BluetoothAccess = .granted {
    didSet { accessChanges += 1 }
  }
  var connected: [BluetoothPeripheral] = []
  /// What `access` becomes when the user answers the prompt.
  var answer: BluetoothAccess = .granted
  /// While `true` the prompt stays open until `answerPrompt()` or cancellation.
  var holdsPrompt = false

  private(set) var accessChanges = 0
  private(set) var promptCount = 0
  private(set) var promptCancelCount = 0
  private(set) var snapshotCount = 0
  private(set) var observations: [Observation] = []
  /// "observe" and "snapshot" in the order they were called.
  private(set) var callLog: [String] = []
  private var onEvent: (@MainActor (BluetoothEvent) -> Void)?
  private var pendingPrompt: CheckedContinuation<Bool, any Error>?

  var observeCount: Int { observations.count }
  var liveObservations: Int { observations.filter { !$0.isCancelled }.count }

  func requestAccess() async throws -> Bool {
    promptCount += 1
    if holdsPrompt {
      return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { pendingPrompt = $0 }
      } onCancel: {
        Task { @MainActor in
          self.promptCancelCount += 1
          self.pendingPrompt?.resume(throwing: CancellationError())
          self.pendingPrompt = nil
        }
      }
    }
    access = answer
    return access == .granted
  }

  func answerPrompt() {
    access = answer
    pendingPrompt?.resume(returning: access == .granted)
    pendingPrompt = nil
  }

  func connectedPeripherals() -> [BluetoothPeripheral] {
    snapshotCount += 1
    callLog.append("snapshot")
    return connected
  }

  func observe(
    _ onEvent: @escaping @MainActor (BluetoothEvent) -> Void
  ) -> any BluetoothObservation {
    let observation = Observation()
    observations.append(observation)
    callLog.append("observe")
    self.onEvent = onEvent
    return observation
  }

  /// Connects a device both in the snapshot and as an event, as the real stack does.
  func connect(_ peripheral: BluetoothPeripheral) {
    connected.append(peripheral)
    onEvent?(.connected(peripheral))
  }

  func disconnect(_ peripheral: BluetoothPeripheral) {
    connected.removeAll { $0.address == peripheral.address }
    onEvent?(.disconnected(address: peripheral.address))
  }

  func wake() {
    onEvent?(.wake)
  }

  /// Delivers an event without touching the snapshot.
  func emit(_ event: BluetoothEvent) {
    onEvent?(event)
  }
}

@MainActor
final class FakeBatteryReader: PeripheralBatteryReader {
  var readings: [String: Int] = [:]
  private(set) var readCount = 0

  func levels() -> [String: Int] {
    readCount += 1
    return readings
  }
}

@MainActor
final class OpenedURLs {
  private(set) var urls: [URL] = []

  func record(_ url: URL) {
    urls.append(url)
  }
}
