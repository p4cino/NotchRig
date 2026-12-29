import Foundation
import NotchPluginSDK

#if os(macOS)
  import AppKit
  import SwiftUI
#endif

/// Offline media, image, and document converter for files dropped on the notch.
///
/// Everything runs locally with zero network access and zero privacy permissions. Outputs are
/// written into a private per-session `0700` temporary directory and deleted on Clear or `stop()`.
public final class FileConverterPlugin: NotchPlugin, FileDropReceiver {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.file-converter"),
    name: L10n.string("File Converter"),
    shortName: L10n.string("Convert"),
    summary: L10n.string("Offline conversion for images, video, audio, and documents."),
    category: .productivity,
    systemImage: "arrow.triangle.2.circlepath",
    isEnabledByDefault: false,
    permissions: [],
    tabGroup: .files
  )

  private(set) var model: FileConverterModel?
  private let services: FileConverterServices

  #if os(macOS)
    public convenience init() {
      self.init(services: .system)
    }
  #endif

  init(services: FileConverterServices) {
    self.services = services
  }

  public var fileDropOffer: FileDropOffer {
    FileDropOffer(
      title: L10n.string("Convert"),
      systemImage: "arrow.triangle.2.circlepath",
      accepted: .fileExtensions(ConverterFormat.supportedInputExtensions),
      maximumFileCount: ConverterFormat.maximumFileCount
    )
  }

  public func start(context: PluginContext) {
    model = FileConverterModel(context: context, services: services)
  }

  public func stop() {
    model?.stop()
    model = nil
  }

  public func receiveDroppedFiles(_ urls: [URL]) {
    model?.receiveDroppedFiles(urls)
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(FileConverterView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(FileConverterSettingsView(model: $0)) }
    }
  #endif
}
