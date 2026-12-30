import Foundation
import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Announces external drives when they connect and ejects them safely.
///
/// It reads volume metadata only (name, format, capacity, flags) and never a volume's contents, so
/// it needs no permission. Eject asks macOS to unmount and eject without forcing: a volume that is
/// in use stays mounted and the reason macOS gives is shown.
public final class DisksPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchrig.disks"),
    name: L10n.string("Disks"),
    shortName: L10n.string("Disks"),
    summary: L10n.string("See external drives when they connect and eject them safely."),
    category: .system,
    systemImage: "externaldrive",
    isEnabledByDefault: false,
    permissions: [],
    tabGroup: .system
  )

  private(set) var model: DisksModel?
  private let source: any DiskSource
  private let ejector: any DiskEjecting
  private let clock: DiskClock

  #if os(macOS)
    @MainActor
    public convenience init() {
      self.init(source: WorkspaceDiskSource(), ejector: WorkspaceDiskEjector(), clock: .system)
    }
  #endif

  init(source: any DiskSource, ejector: any DiskEjecting, clock: DiskClock) {
    self.source = source
    self.ejector = ejector
    self.clock = clock
  }

  public func start(context: PluginContext) {
    model = DisksModel(context: context, source: source, ejector: ejector, clock: clock)
  }

  public func stop() {
    model?.stop()
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(DisksView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(DisksSettingsView(model: $0)) }
    }
  #endif
}
