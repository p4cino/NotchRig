#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  struct BluetoothBatteryView: View {
    let model: BluetoothBatteryModel

    var body: some View {
      Group {
        if model.access == .granted {
          DeviceListView(model: model)
        } else {
          BluetoothAccessView(model: model)
        }
      }
      .onAppear(perform: model.checkAccess)
    }
  }

  /// Explains why nothing is listed and offers the one action that can change it.
  struct BluetoothAccessView: View {
    let model: BluetoothBatteryModel

    var body: some View {
      VStack(spacing: 10) {
        Image(systemName: "headphones")
          .font(.system(size: 28, weight: .medium))
          .foregroundStyle(.secondary)
        Text(message)
          .multilineTextAlignment(.center)
          .foregroundStyle(.secondary)
        if model.access.isActionable {
          Button(
            model.access == .denied
              ? L10n.string("Open System Settings") : L10n.string("Connect Bluetooth"),
            systemImage: "headphones",
            action: model.connect
          )
          .buttonStyle(.notchProminent)
          .disabled(model.isRequestingAccess)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .notchCard()
    }

    private var message: String {
      switch model.access {
      case .undetermined:
        L10n.string(
          "See when headphones, mice and keyboards connect, and how much battery they have left.")
      case .denied:
        L10n.string("Bluetooth access is turned off for Notch Hub.")
      case .restricted:
        L10n.string("Bluetooth access is restricted on this Mac.")
      case .unavailable:
        L10n.string("Bluetooth is not available in this build of Notch Hub.")
      case .granted:
        ""
      }
    }
  }

  struct DeviceListView: View {
    let model: BluetoothBatteryModel

    var body: some View {
      let devices = model.devices
      Group {
        if devices.isEmpty {
          VStack(spacing: 6) {
            Image(systemName: "headphones")
              .font(.system(size: 28, weight: .medium))
              .foregroundStyle(.secondary)
            Text(L10n.string("No Bluetooth accessories connected"))
              .font(.headline)
              .lineLimit(1)
            Text(L10n.string("Headphones, mice and keyboards appear here when they connect."))
              .font(.callout)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          ScrollView {
            VStack(spacing: 8) {
              ForEach(devices) { device in
                DeviceRow(device: device)
              }
            }
          }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .notchCard()
    }
  }

  struct DeviceRow: View {
    let device: BluetoothBatteryModel.Device

    var body: some View {
      HStack(spacing: 10) {
        Image(systemName: device.peripheral.kind.systemImage)
          .frame(width: 24)
          .foregroundStyle(device.isLow ? .orange : .primary)
        VStack(alignment: .leading, spacing: 1) {
          Text(device.peripheral.name)
            .font(.callout.weight(.medium))
            .lineLimit(1)
          Text(device.peripheral.kind.title)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Spacer(minLength: 8)
        battery
      }
      .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var battery: some View {
      switch device.battery {
      case .level(let percent):
        HStack(spacing: 8) {
          if device.isLow {
            Text(L10n.string("Low"))
              .font(.caption2.weight(.semibold))
              .foregroundStyle(.orange)
              .padding(.horizontal, 6)
              .padding(.vertical, 2)
              .background(.orange.opacity(0.16), in: Capsule())
          }
          gauge(percent: percent)
          Text("\(percent)%")
            .font(.callout.monospacedDigit())
            .frame(minWidth: 40, alignment: .trailing)
        }
      case .pending:
        Text(L10n.string("Reading battery…"))
          .font(.caption)
          .foregroundStyle(.secondary)
      case .unavailable:
        Text(L10n.string("Battery unavailable"))
          .font(.caption)
          .foregroundStyle(.secondary)
          .help(
            L10n.string("This accessory does not report its battery through a public macOS API."))
      }
    }

    private func gauge(percent: Int) -> some View {
      let fraction = min(1.0, max(0.0, Double(percent) / 100.0))
      return ZStack(alignment: .leading) {
        Capsule().fill(.white.opacity(0.12))
        Capsule()
          .fill(device.isLow ? Color.orange : Color.green)
          .scaleEffect(x: fraction, y: 1, anchor: .leading)
      }
      .clipShape(.capsule)
      .frame(width: 56, height: 6)
    }
  }
#endif
