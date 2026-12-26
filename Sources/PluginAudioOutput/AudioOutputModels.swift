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

struct AudioOutputDevice: Identifiable, Hashable, Sendable {
  /// The CoreAudio device UID. Unlike the numeric device ID it survives reconnecting.
  let id: String
  let name: String
  let transport: AudioOutputTransport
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
}
