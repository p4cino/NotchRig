import NotchPluginSDK
import PluginMediaCore

#if os(macOS)
  import SwiftUI
#endif

/// A live waveform of the system audio, drawn only while music plays and the notch shows it.
public final class AudioWaveformPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.audio-waveform"),
    name: "Audio Waveform",
    shortName: "Wave",
    summary: "Live waveform of the system audio, after you press Connect to allow recording it.",
    category: .media,
    systemImage: "waveform",
    isEnabledByDefault: true,
    permissions: [.audioCapture]
  )

  // SCAFFOLD: the model, the process-tap wrapper and the views are added by the module's owner.
  public func start(context: PluginContext) {}

  public func stop() {}
}
