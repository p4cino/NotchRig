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
    permissions: [],
    tabGroup: .audio
  )

  private(set) var model: AudioOutputModel?
  private let provider: any AudioOutputProvider

  init(provider: any AudioOutputProvider) {
    self.provider = provider
  }

  public func start(context: PluginContext) {
    model = AudioOutputModel(context: context, provider: provider)
  }

  public func stop() {
    model?.shutDown()
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(AudioOutputView(model: $0)) }
    }
  #endif
}
