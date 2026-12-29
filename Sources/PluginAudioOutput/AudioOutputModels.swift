import Foundation

/// How an output device is connected, for the icon and the label next to its name.
enum AudioOutputTransport: Hashable, Sendable {
  case builtIn
  case bluetooth
  case usb
  /// HDMI and DisplayPort.
  case hdmi
  case airPlay
  case virtual
  case other
}

extension AudioOutputTransport {
  /// CoreAudio's `kAudioDeviceTransportType…` values: four ASCII characters in a `UInt32`.
  ///
  /// Spelled out here so the mapping is plain Swift and testable without CoreAudio; a macOS test
  /// checks them against the framework's own constants.
  enum RawType {
    static let builtIn = fourCharacterCode("bltn")
    static let bluetooth = fourCharacterCode("blue")
    static let bluetoothLE = fourCharacterCode("blea")
    static let usb = fourCharacterCode("usb ")
    static let hdmi = fourCharacterCode("hdmi")
    static let displayPort = fourCharacterCode("dprt")
    static let airPlay = fourCharacterCode("airp")
    static let virtual = fourCharacterCode("virt")

    private static func fourCharacterCode(_ code: StaticString) -> UInt32 {
      code.withUTF8Buffer { bytes in
        bytes.reduce(0) { $0 << 8 | UInt32($1) }
      }
    }
  }

  /// Maps a `kAudioDevicePropertyTransportType` value. Aggregate devices, PCI, FireWire,
  /// Thunderbolt and anything unknown are `.other`.
  init(transportType: UInt32) {
    switch transportType {
    case RawType.builtIn: self = .builtIn
    case RawType.bluetooth, RawType.bluetoothLE: self = .bluetooth
    case RawType.usb: self = .usb
    case RawType.hdmi, RawType.displayPort: self = .hdmi
    case RawType.airPlay: self = .airPlay
    case RawType.virtual: self = .virtual
    default: self = .other
    }
  }

  /// The small label next to a device's name.
  var title: String {
    switch self {
    case .builtIn: L10n.string("Built-in")
    case .bluetooth: L10n.string("Bluetooth")
    case .usb: L10n.string("USB")
    case .hdmi: L10n.string("HDMI")
    case .airPlay: L10n.string("AirPlay")
    case .virtual, .other: L10n.string("Virtual")
    }
  }

  /// SF Symbol name.
  var systemImage: String {
    switch self {
    case .builtIn: "laptopcomputer"
    case .bluetooth: "headphones"
    case .usb: "cable.connector"
    case .hdmi: "display"
    case .airPlay: "airplayaudio"
    case .virtual, .other: "speaker.wave.2"
    }
  }
}

struct AudioOutputDevice: Identifiable, Hashable, Sendable {
  /// UIDs starting with this are the private devices Notch Hub creates itself, such as the
  /// aggregate device behind the audio waveform. They are not something to switch to.
  ///
  /// `PluginAudioWaveform` names its aggregate device with the same prefix. Plugins cannot import
  /// each other, so each side keeps its own copy of this constant: change both together.
  static let privateUIDPrefix = "dev.notchhub."

  /// The CoreAudio device UID. Unlike the numeric device ID it survives reconnecting.
  let id: String
  let name: String
  let transport: AudioOutputTransport

  /// Whether a device that has output streams belongs in the list.
  static func isListable(uid: String, isHidden: Bool) -> Bool {
    !isHidden && !uid.hasPrefix(privateUIDPrefix)
  }
}

/// Everything the switcher shows, read in one go so a render never mixes two moments.
struct AudioOutputState: Hashable, Sendable {
  /// Output devices in a stable order (by name, then UID).
  var devices: [AudioOutputDevice]
  /// UID of the current default output, if it is one of `devices`.
  var defaultID: String?

  static let empty = AudioOutputState(devices: [], defaultID: nil)
}

enum AudioOutputError: Error, Hashable, Sendable {
  /// The device disappeared between listing it and selecting it.
  case deviceNotFound
  /// CoreAudio refused; the payload is its `OSStatus`.
  case failed(Int32)

  /// One line for the view.
  var message: String {
    switch self {
    case .deviceNotFound: L10n.string("That output is no longer available.")
    case .failed(let status): L10n.format("macOS refused the change (%d).", status)
    }
  }
}
