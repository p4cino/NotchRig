import Foundation
import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Local clipboard history manager with privacy filtering and offline Vision OCR.
public final class ClipboardOCRPlugin: NotchPlugin, FileDropReceiver {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchrig.clipboard-ocr"),
    name: L10n.string("Clipboard & OCR"),
    shortName: L10n.string("Clipboard"),
    summary: L10n.string(
      "Local clipboard history, privacy filtering and offline Vision OCR of images and screen areas."
    ),
    category: .productivity,
    systemImage: "doc.on.clipboard",
    isEnabledByDefault: true,
    permissions: [.screenRecording]
  )

  private(set) var model: ClipboardOCRModel?
  private let services: ClipboardServices

  #if canImport(AppKit)
    /// `hidesFromScreenCapture` is the host's "Hide from screen capture" setting. The screen
    /// selection overlay follows it, read each time the overlay opens.
    public convenience init(
      hidesFromScreenCapture: @escaping @MainActor @Sendable () -> Bool = { true }
    ) {
      self.init(services: .system(hidesFromScreenCapture: hidesFromScreenCapture))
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
      title: L10n.string("Recognize Text"), systemImage: "text.viewfinder",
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
