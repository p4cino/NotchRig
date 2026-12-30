import Foundation
import NotchPluginSDK

#if os(macOS)
  import AppKit
  import SwiftUI
#endif

/// Shows downloads in progress in the Downloads folder as a Live Activity with a progress bar, and
/// lets the user drag a finished file out of the notch or reveal it in Finder.
///
/// The Downloads folder is protected by macOS. The plugin does not touch it, and so triggers no
/// prompt, until the user presses *Connect*. It never reads file contents (only two numbers from a
/// Safari download's `Info.plist`), and names and sizes stay in memory.
public final class DownloadsActivityPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchrig.downloads-activity"),
    name: L10n.string("Downloads"),
    summary: L10n.string(
      "Progress of downloads in the Downloads folder, with drag-out of finished files."),
    category: .productivity,
    systemImage: "arrow.down.circle",
    isEnabledByDefault: false,
    permissions: [.downloadsFolder],
    tabGroup: .files
  )

  private(set) var model: DownloadsModel?
  private let folder: any DownloadsFolder
  private let clock: DownloadsClock
  private let open: @MainActor @Sendable (URL) -> Void
  private let reveal: @MainActor @Sendable (URL) -> Void

  #if os(macOS)
    public convenience init() {
      self.init(
        folder: SystemDownloadsFolder(),
        clock: .system,
        open: { NSWorkspace.shared.open($0) },
        reveal: { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
      )
    }
  #endif

  init(
    folder: any DownloadsFolder,
    clock: DownloadsClock,
    open: @escaping @MainActor @Sendable (URL) -> Void,
    reveal: @escaping @MainActor @Sendable (URL) -> Void
  ) {
    self.folder = folder
    self.clock = clock
    self.open = open
    self.reveal = reveal
  }

  public func start(context: PluginContext) {
    model = DownloadsModel(
      context: context, folder: folder, clock: clock, open: open, reveal: reveal)
  }

  public func stop() {
    model?.stop()
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(DownloadsView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(DownloadsSettingsView(model: $0)) }
    }
  #endif
}
