import Foundation
import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Local clipboard history manager with privacy filtering and offline Vision OCR.
public final class ClipboardOCRPlugin: NotchPlugin, FileDropReceiver {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.clipboard-ocr"),
    name: "Clipboard & OCR",
    shortName: "Clipboard",
    summary:
      "Local clipboard history with instant search, privacy filtering and offline Vision OCR.",
    category: .productivity,
    systemImage: "doc.on.clipboard",
    isEnabledByDefault: true,
    permissions: []
  )

  private(set) var model: ClipboardOCRModel?
  private let services: ClipboardServices

  #if canImport(AppKit)
    public convenience init() {
      self.init(services: .system)
    }
  #endif

  init(services: ClipboardServices) {
    self.services = services
  }

  public func start(context: PluginContext) {
    model = ClipboardOCRModel(context: context, services: services)
  }

  public func stop() {
    model?.stop()
    model = nil
  }

  /// One image at a time: the recognizer reads one, and other files are not its business.
  public var fileDropOffer: FileDropOffer {
    FileDropOffer(
      title: "Recognize Text", systemImage: "text.viewfinder",
      accepted: .fileExtensions(ClipboardOCRModel.supportedImageExtensions),
      maximumFileCount: 1)
  }

  public func receiveDroppedFiles(_ urls: [URL]) {
    model?.ocrDroppedFiles(urls)
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(ClipboardOCRView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(ClipboardOCRSettingsView(model: $0)) }
    }
  #endif
}
