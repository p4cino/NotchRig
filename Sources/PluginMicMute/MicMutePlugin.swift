import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// One-click global microphone mute, with a badge in the compact notch while muted.
public final class MicMutePlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.mic-mute"),
    name: "Microphone Mute",
    shortName: "Mic",
    summary: "One-click global microphone mute with a status badge in the notch.",
    category: .communication,
    systemImage: "mic"
  )

  private(set) var model: MicMuteModel?
  private let control: any MicrophoneControl

  init(control: any MicrophoneControl) {
    self.control = control
  }

  public func start(context: PluginContext) {
    model = MicMuteModel(context: context, control: control)
  }

  public func stop() {
    model?.shutDown()
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(MicMuteView(model: $0)) }
    }
  #endif
}
