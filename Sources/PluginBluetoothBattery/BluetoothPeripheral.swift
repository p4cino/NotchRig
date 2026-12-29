import Foundation

/// What a connected accessory is, derived from its Bluetooth class of device and its name.
enum PeripheralKind: String, Hashable, Codable, Sendable {
  case headphones
  case speaker
  case keyboard
  case mouse
  case trackpad
  case gamepad

  var title: String {
    switch self {
    case .headphones: L10n.string("Headphones")
    case .speaker: L10n.string("Speaker")
    case .keyboard: L10n.string("Keyboard")
    case .mouse: L10n.string("Mouse")
    case .trackpad: L10n.string("Trackpad")
    case .gamepad: L10n.string("Game Controller")
    }
  }

  /// SF Symbol name.
  var systemImage: String {
    switch self {
    case .headphones: "headphones"
    case .speaker: "hifispeaker"
    case .keyboard: "keyboard"
    case .mouse: "computermouse"
    case .trackpad: "rectangle.and.hand.point.up.left"
    case .gamepad: "gamecontroller"
    }
  }

  private static let audioMajor: UInt32 = 0x04
  private static let peripheralMajor: UInt32 = 0x05

  /// Classifies a device by the major and minor class that `IOBluetoothDevice` reports (the minor
  /// class is the 6-bit field of the Bluetooth class of device). Returns `nil` for devices that
  /// are not accessories, such as phones and computers, so that they are never announced.
  static func classify(major: UInt32, minor: UInt32, name: String) -> Self? {
    switch major {
    case audioMajor:
      switch minor {
      // Uncategorized, wearable headset, hands-free and headphones. AirPods report headphones.
      case 0x00, 0x01, 0x02, 0x06: return .headphones
      // Loudspeaker, portable audio and hi-fi audio.
      case 0x05, 0x07, 0x0A: return .speaker
      default: return nil
      }
    case peripheralMajor:
      // Bits 4-5 tell keyboards and pointing devices apart, bits 0-3 refine the type.
      let isTrackpad = name.localizedCaseInsensitiveContains("trackpad")
      switch minor & 0x30 {
      case 0x10, 0x30: return .keyboard
      case 0x20: return isTrackpad ? .trackpad : .mouse
      default:
        // Joystick and gamepad. Remote controls, tablets and the rest are not worth announcing.
        return minor == 0x01 || minor == 0x02 ? .gamepad : nil
      }
    default:
      return nil
    }
  }
}

/// Helpers for Bluetooth device addresses, which arrive as "AA-BB-CC-DD-EE-FF" from IOBluetooth and
/// in either spelling from the IORegistry.
enum BluetoothAddress {
  /// Lowercase, dash separated, or `nil` when `raw` is not six bytes of hexadecimal.
  static func normalize(_ raw: String) -> String? {
    let digits = raw.filter { $0 != "-" && $0 != ":" }.lowercased()
    guard digits.count == 12, digits.allSatisfy(\.isHexDigit) else { return nil }
    let characters = Array(digits)
    return stride(from: 0, to: 12, by: 2)
      .map { String(characters[$0..<$0 + 2]) }
      .joined(separator: "-")
  }
}

/// A connected Bluetooth accessory.
struct BluetoothPeripheral: Hashable, Identifiable, Sendable {
  /// Normalized address, see `BluetoothAddress`.
  let address: String
  let name: String
  let kind: PeripheralKind

  var id: String { address }

  init(address: String, name: String, kind: PeripheralKind) {
    self.address = address
    self.name = name
    self.kind = kind
  }
}
