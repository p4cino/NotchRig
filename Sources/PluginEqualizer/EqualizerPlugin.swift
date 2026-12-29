import NotchPluginSDK
import PluginMediaCore

#if os(macOS)
  import SwiftUI
#endif

/// 5-band system equalizer with built-in/custom presets, per-player preset binding, and automatic
/// active-call bypass.
///
/// Never creates taps, call listeners, or permission prompts at `start()` unless the user already
/// pressed Connect on this build.
public final class EqualizerPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.equalizer"),
    name: L10n.string("Equalizer"),
    shortName: L10n.string("EQ"),
    summary: L10n.string(
      "5-band system EQ with per-player presets and automatic active-call bypass."),
    category: .media,
    systemImage: "slider.horizontal.3",
    isEnabledByDefault: false,
    permissions: [.audioCapture],
    tabGroup: .audio
  )

  private(set) var model: EqualizerModel?
  private let media: MediaCoordinator
  private let services: EqualizerServices
  private let clock: MediaClock

  init(media: MediaCoordinator, services: EqualizerServices, clock: MediaClock = .system) {
    self.media = media
    self.services = services
    self.clock = clock
  }

  public func start(context: PluginContext) {
    let model = EqualizerModel(
      context: context, media: media, services: services, clock: clock)
    self.model = model
    model.begin()
  }

  public func stop() {
    model?.shutDown()
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(EqualizerView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(EqualizerSettingsView(model: $0)) }
    }
  #endif
}
