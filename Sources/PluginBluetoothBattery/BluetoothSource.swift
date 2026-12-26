import Foundation

enum BluetoothAccess: Hashable, Sendable {
  /// macOS will show a prompt when asked.
  case undetermined
  /// The user refused. Only System Settings can change this.
  case denied
  /// A profile or parental control forbids it. The user cannot change this.
  case restricted
  /// This build cannot ask: the app bundle has no Bluetooth usage description.
  case unavailable
  case granted

  /// True when the user can still do something about it.
  var isActionable: Bool {
    self == .undetermined || self == .denied
  }
}

enum BluetoothEvent: Hashable, Sendable {
  case connected(BluetoothPeripheral)
  case disconnected(address: String)
  /// The Mac woke from sleep. Accessories may have dropped without notice and may be about to
  /// come back.
  case wake
}

/// A subscription to Bluetooth events. `cancel()` is synchronous and idempotent, and no event
/// reaches the caller after it returns.
@MainActor
protocol BluetoothObservation: AnyObject {
  func cancel()
}

/// Where connections come from: IOBluetooth in the app, a fake in tests.
@MainActor
protocol BluetoothSource: AnyObject {
  /// Current authorization. Reading it never prompts and touches no Bluetooth API.
  var access: BluetoothAccess { get }

  /// Shows the macOS prompt. Call it only through `PluginContext.requestAccess(to:using:)`. It
  /// must honor cancellation and release everything it created when cancelled.
  func requestAccess() async throws -> Bool

  /// The accessories that are connected now. Call it only while `access` is `.granted`.
  func connectedPeripherals() -> [BluetoothPeripheral]

  /// Starts watching. `onEvent` runs on the main actor. Disconnects are reported for every
  /// accessory that is connected now or connects later, so the caller can take a snapshot after
  /// subscribing without losing a device. Call it only while `access` is `.granted`.
  func observe(_ onEvent: @escaping @MainActor (BluetoothEvent) -> Void) -> any BluetoothObservation
}

/// Battery levels of the connected accessories that report one through a public API.
@MainActor
protocol PeripheralBatteryReader: AnyObject {
  /// Percentages from 1 to 100 keyed by normalized address. Absent means "not reported".
  func levels() -> [String: Int]
}

/// Time as the model sees it, replaceable in tests.
struct BluetoothClock: Sendable {
  var now: @MainActor @Sendable () -> Date
  /// Throws `CancellationError` when the surrounding task is cancelled.
  var sleep: @MainActor @Sendable (TimeInterval) async throws -> Void

  static let system = Self(
    now: { Date() },
    sleep: { try await Task.sleep(for: .seconds($0), clock: .continuous) }
  )
}
