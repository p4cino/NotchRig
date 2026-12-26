import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// One-click switching of the default sound output, from the expanded notch or the Command Palette.
public final class AudioOutputPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.audio-output"),
    name: "Audio Output",
    shortName: "Output",
    summary: "Switch the sound output between speakers, headphones, AirPods and other devices.",
    category: .media,
    systemImage: "speaker.wave.2",
    isEnabledByDefault: true,
    permissions: []
  )

  // SCAFFOLD: the model, the CoreAudio provider and the views are added by the module's owner.
  public func start(context: PluginContext) {}

  public func stop() {}
}
