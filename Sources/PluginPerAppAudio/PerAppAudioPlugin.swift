import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Per-application volume mixer powered by Core Audio Process Taps.
///
/// Never creates taps, listeners, or permission prompts at `start()` unless the user already
/// pressed Connect on this build.
public final class PerAppAudioPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchrig.per-app-audio"),
    name: L10n.string("Per-App Audio"),
    shortName: L10n.string("Mixer"),
    summary: L10n.string(
      "Per-application volume sliders and mute buttons using Core Audio Process Taps."),
    category: .media,
    systemImage: "slider.vertical.3",
    isEnabledByDefault: false,
    permissions: [.audioCapture],
    tabGroup: .audio
  )

  private(set) var model: PerAppAudioModel?
  private let services: PerAppAudioServices
  private let clock: PerAppAudioClock

  init(services: PerAppAudioServices, clock: PerAppAudioClock = .system) {
    self.services = services
    self.clock = clock
  }

  public func start(context: PluginContext) {
    let model = PerAppAudioModel(context: context, services: services, clock: clock)
    self.model = model
    model.begin()
  }

  public func stop() {
    model?.shutDown()
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(PerAppAudioView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(PerAppAudioSettingsView(model: $0)) }
    }
  #endif
}
