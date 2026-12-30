import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// One-click global microphone mute, with a badge in the compact notch while muted.
public final class MicMutePlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchrig.mic-mute"),
    name: L10n.string("Microphone Mute"),
    shortName: L10n.string("Mic"),
    summary: L10n.string("One-click global microphone mute with a status badge in the notch."),
    category: .communication,
    systemImage: "mic",
    isEnabledByDefault: true,
    tabGroup: .calls
  )

  private(set) var model: MicMuteModel?
  private let control: any MicrophoneControl
  private let makeHotkeyRegistrar: @MainActor () -> any GlobalHotkeyRegistrar

  init(
    control: any MicrophoneControl,
    makeHotkeyRegistrar: @escaping @MainActor () -> any GlobalHotkeyRegistrar = {
      UnavailableGlobalHotkeyRegistrar()
    }
  ) {
    self.control = control
    self.makeHotkeyRegistrar = makeHotkeyRegistrar
  }

  public func start(context: PluginContext) {
    model = MicMuteModel(
      context: context,
      control: control,
      hotkeyRegistrar: makeHotkeyRegistrar()
    )
  }

  public func stop() {
    model?.shutDown()
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(MicMuteView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(MicMuteSettingsView(model: $0)) }
    }
  #endif
}
