#if os(macOS)
  import AppKit
  import CoreBluetooth
  import Foundation
  import IOBluetooth

  /// Reads connections through IOBluetooth and authorization through CoreBluetooth.
  ///
  /// Creating the source touches nothing. No IOBluetooth type is used unless `access` is
  /// `.granted`, and the only call that can show the macOS prompt is `requestAccess()`.
  @MainActor
  final class IOBluetoothSource: BluetoothSource {
    private static let usageDescriptionKey = "NSBluetoothAlwaysUsageDescription"

    var access: BluetoothAccess {
      // Creating a CBCentralManager in a bundle without a usage description aborts the process,
      // for example under `swift run`. Report the build as unable to ask instead.
      guard Bundle.main.object(forInfoDictionaryKey: Self.usageDescriptionKey) is String else {
        return .unavailable
      }
      return switch CBManager.authorization {
      case .allowedAlways: .granted
      case .notDetermined: .undetermined
      case .restricted: .restricted
      case .denied: .denied
      @unknown default: .denied
      }
    }

    func requestAccess() async throws -> Bool {
      guard access == .undetermined else { return access == .granted }
      try await BluetoothAuthorizationPrompt().run()
      return access == .granted
    }

    func connectedPeripherals() -> [BluetoothPeripheral] {
      guard access == .granted else { return [] }
      return Self.connectedDevices().compactMap(BluetoothPeripheral.init(device:))
    }

    func observe(
      _ onEvent: @escaping @MainActor (BluetoothEvent) -> Void
    ) -> any BluetoothObservation {
      IOBluetoothObservation(onEvent: onEvent)
    }

    fileprivate static func connectedDevices() -> [IOBluetoothDevice] {
      let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
      return paired.filter { $0.isConnected() }
    }
  }

  extension BluetoothPeripheral {
    /// `nil` for anything that is not an accessory, or has no usable address.
    nonisolated init?(device: IOBluetoothDevice) {
      let name = device.name ?? ""
      guard let raw = device.addressString, let address = BluetoothAddress.normalize(raw),
        let kind = PeripheralKind.classify(
          major: device.deviceClassMajor, minor: device.deviceClassMinor, name: name)
      else { return nil }
      self.init(address: address, name: name.isEmpty ? kind.title : name, kind: kind)
    }
  }

  // MARK: Authorization prompt

  /// Shows the Bluetooth prompt by creating a `CBCentralManager`, the only way macOS offers.
  ///
  /// The manager exists only while the prompt is open. The result is read from
  /// `CBManager.authorization`, never from the manager's power state, because Bluetooth can be
  /// switched off while access is granted.
  @MainActor
  private final class BluetoothAuthorizationPrompt: NSObject,
    @preconcurrency CBCentralManagerDelegate
  {
    private var manager: CBCentralManager?
    private var continuation: CheckedContinuation<Void, any Error>?

    func run() async throws {
      try Task.checkCancellation()
      try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          self.continuation = continuation
          manager = CBCentralManager(
            delegate: self,
            queue: .main,
            options: [CBCentralManagerOptionShowPowerAlertKey: false]
          )
        }
      } onCancel: {
        Task { @MainActor in self.finish(throwing: CancellationError()) }
      }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
      // Without a Bluetooth controller the authorization may stay undetermined for good.
      if CBManager.authorization != .notDetermined || central.state == .unsupported {
        finish(throwing: nil)
      }
    }

    private func finish(throwing error: (any Error)?) {
      manager?.delegate = nil
      manager = nil
      guard let continuation else { return }
      self.continuation = nil
      if let error {
        continuation.resume(throwing: error)
      } else {
        continuation.resume()
      }
    }
  }

  // MARK: Observation

  /// Receives IOBluetooth callbacks on whatever thread they arrive, copies what it needs into
  /// `Sendable` values and forwards them. It holds no mutable state.
  private final class IOBluetoothCallbackTarget: NSObject, Sendable {
    enum Delivery: Sendable {
      case connected(BluetoothPeripheral)
      case disconnected(address: String)
    }

    private let deliver: @Sendable (Delivery) -> Void

    init(deliver: @escaping @Sendable (Delivery) -> Void) {
      self.deliver = deliver
    }

    @objc func deviceConnected(
      _ notification: IOBluetoothUserNotification, device: IOBluetoothDevice
    ) {
      guard let peripheral = BluetoothPeripheral(device: device) else { return }
      deliver(.connected(peripheral))
    }

    @objc func deviceDisconnected(
      _ notification: IOBluetoothUserNotification, device: IOBluetoothDevice
    ) {
      guard let raw = device.addressString, let address = BluetoothAddress.normalize(raw) else {
        return
      }
      deliver(.disconnected(address: address))
    }
  }

  /// One connect notification, one disconnect notification per connected accessory, and a wake
  /// observer. `cancel()` removes all of them synchronously.
  ///
  /// IOBluetooth documents neither the delivery thread nor whether a disconnect notification fires
  /// only once, so nothing relies on either: callbacks hop to the main queue and are dropped once
  /// `isCancelled` is set, and the disconnect notification of an accessory is always replaced when
  /// that accessory connects again.
  @MainActor
  private final class IOBluetoothObservation: BluetoothObservation {
    private var isCancelled = false
    private var onEvent: (@MainActor (BluetoothEvent) -> Void)?
    private var target: IOBluetoothCallbackTarget?
    private var connectNotification: IOBluetoothUserNotification?
    private var disconnectNotifications: [String: IOBluetoothUserNotification] = [:]
    private var wakeObserver: (any NSObjectProtocol)?

    init(onEvent: @escaping @MainActor (BluetoothEvent) -> Void) {
      self.onEvent = onEvent
      let target = IOBluetoothCallbackTarget { [weak self] delivery in
        // Always asynchronous, so events keep their order whichever thread they arrive on.
        DispatchQueue.main.async {
          MainActor.assumeIsolated { self?.receive(delivery) }
        }
      }
      self.target = target
      connectNotification = IOBluetoothDevice.register(
        forConnectNotifications: target,
        selector: #selector(IOBluetoothCallbackTarget.deviceConnected(_:device:))
      )
      watchConnectedDevices()
      wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.receiveWake() }
      }
    }

    isolated deinit {
      cancel()
    }

    func cancel() {
      isCancelled = true
      onEvent = nil
      connectNotification?.unregister()
      connectNotification = nil
      for notification in disconnectNotifications.values {
        notification.unregister()
      }
      disconnectNotifications.removeAll()
      if let wakeObserver {
        NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
      }
      wakeObserver = nil
      target = nil
    }

    private func receive(_ delivery: IOBluetoothCallbackTarget.Delivery) {
      guard !isCancelled else { return }
      switch delivery {
      case .connected(let peripheral):
        let isStillConnected = watch(address: peripheral.address)
        onEvent?(.connected(peripheral))
        if !isStillConnected {
          // Report the drop after the connection, never before it.
          onEvent?(.disconnected(address: peripheral.address))
        }
      case .disconnected(let address):
        disconnectNotifications.removeValue(forKey: address)?.unregister()
        onEvent?(.disconnected(address: address))
      }
    }

    private func receiveWake() {
      guard !isCancelled else { return }
      // Accessories that were connected before sleep may have lost their notification.
      watchConnectedDevices()
      onEvent?(.wake)
    }

    private func watchConnectedDevices() {
      for device in IOBluetoothSource.connectedDevices() {
        if let peripheral = BluetoothPeripheral(device: device),
          !watch(address: peripheral.address)
        {
          onEvent?(.disconnected(address: peripheral.address))
        }
      }
    }

    /// Registers a fresh disconnect notification for `address`, replacing any older one. Returns
    /// `false` when the accessory has already dropped, in which case nothing would ever announce it.
    private func watch(address: String) -> Bool {
      guard let target, let device = IOBluetoothDevice(addressString: address) else { return true }
      disconnectNotifications.removeValue(forKey: address)?.unregister()
      guard
        let notification = device.register(
          forDisconnectNotification: target,
          selector: #selector(IOBluetoothCallbackTarget.deviceDisconnected(_:device:)))
      else { return true }
      guard device.isConnected() else {
        notification.unregister()
        return false
      }
      disconnectNotifications[address] = notification
      return true
    }
  }
#endif
