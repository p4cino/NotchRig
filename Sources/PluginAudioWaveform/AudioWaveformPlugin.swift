import NotchPluginSDK
import PluginMediaCore

#if os(macOS)
  import SwiftUI
#endif

/// A live waveform of the system audio, drawn only while music plays and the notch shows it.
///
/// Nothing is captured until the user presses Connect, and the tap exists only while the waveform
/// (or the opt-in compact `.live` visualizer) is visible and a player is playing; see
/// `WaveformModel`. The optional compact visualizer defaults to `.off`, publishes its descriptor
/// once with `.ambient` priority and empty `relevantContexts`, and never calls `publish()` per
/// frame.
public final class AudioWaveformPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.audio-waveform"),
    name: L10n.string("Audio Waveform"),
    shortName: L10n.string("Wave"),
    summary: L10n.string(
      "Live waveform of the system audio, after you press Connect to allow recording it."),
    category: .media,
    systemImage: "waveform",
    isEnabledByDefault: false,
    permissions: [.audioCapture],
    tabGroup: .audio
  )

  private(set) var model: WaveformModel?
  private let media: MediaCoordinator
  private let services: WaveformServices
  private let clock: MediaClock

  init(media: MediaCoordinator, services: WaveformServices, clock: MediaClock) {
    self.media = media
    self.services = services
    self.clock = clock
  }

  public func start(context: PluginContext) {
    let model = WaveformModel(context: context, media: media, services: services, clock: clock)
    self.model = model
    model.begin()
  }

  public func stop() {
    model?.shutDown()
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(WaveformView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(WaveformSettingsView(model: $0)) }
    }
  #endif
}
