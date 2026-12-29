import Foundation
import NotchPluginSDK

#if os(macOS)
  import AppKit
  import SwiftUI
#endif

/// Announces Bluetooth accessories when they connect and warns when their battery runs low.
///
/// Only what public APIs report is shown: connections from IOBluetooth and the battery that
/// HID accessories (Apple's Magic devices and similar) publish in the IORegistry. AirPods'
/// left, right and case levels need private keys, so they read "battery unavailable".
public final class BluetoothBatteryPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.bluetoothbattery"),
    name: L10n.string("Bluetooth Battery"),
    shortName: L10n.string("Bluetooth"),
    summary: L10n.string(
      "Connection alerts and battery levels for headphones, mice and keyboards."),
    category: .system,
    systemImage: "headphones",
    isEnabledByDefault: false,
    permissions: [.bluetooth],
    tabGroup: .system
  )

  private(set) var model: BluetoothBatteryModel?
  private let source: any BluetoothSource
  private let battery: any PeripheralBatteryReader
  private let clock: BluetoothClock
  private let open: @MainActor @Sendable (URL) -> Void

  #if os(macOS)
    public convenience init() {
      self.init(
        source: IOBluetoothSource(),
        battery: IORegistryBatteryReader(),
        clock: .system,
        open: { NSWorkspace.shared.open($0) }
      )
    }
  #endif

  init(
    source: any BluetoothSource,
    battery: any PeripheralBatteryReader,
    clock: BluetoothClock,
    open: @escaping @MainActor @Sendable (URL) -> Void
  ) {
    self.source = source
    self.battery = battery
    self.clock = clock
    self.open = open
  }

  public func start(context: PluginContext) {
    model = BluetoothBatteryModel(
      context: context, source: source, battery: battery, clock: clock, open: open)
  }

  public func stop() {
    model?.stop()
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(BluetoothBatteryView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(BluetoothBatterySettingsView(model: $0)) }
    }
  #endif
}
