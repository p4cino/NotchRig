import Foundation
import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Temporary shelf for files dropped on the notch, with AirDrop, pinned folders and ZIP archives.
public final class FileShelfPlugin: NotchPlugin, FileDropReceiver {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.file-shelf"),
    name: L10n.string("File Shelf"),
    shortName: L10n.string("Shelf"),
    summary: L10n.string(
      "Holds dropped files for AirDrop, archiving and dragging into other apps."),
    category: .productivity,
    systemImage: "tray.full",
    isEnabledByDefault: true,
    tabGroup: .files
  )

  private(set) var model: FileShelfModel?
  private let services: FileShelfServices

  #if canImport(AppKit)
    public convenience init() {
      self.init(services: .system)
    }
  #endif

  init(services: FileShelfServices) {
    self.services = services
  }

  public func start(context: PluginContext) {
    model = FileShelfModel(context: context, services: services)
  }

  public func stop() {
    // Kills a running `zip` or `unzip` before the call returns, so quitting leaves no orphan.
    model?.cancelArchiveJob()
    model = nil
  }

  public func receiveDroppedFiles(_ urls: [URL]) {
    model?.stage(urls)
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(FileShelfView(model: $0)) }
    }
  #endif
}
