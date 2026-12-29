import Foundation
import NotchPluginSDK

#if os(macOS)
  import AppKit
  import SwiftUI
#endif

/// Local Wi-Fi QR file sharing plugin.
///
/// Binds zero sockets and triggers zero prompts at `start()`. Dropping a single regular file spins
/// up a temporary, token-gated `Network.framework` HTTP server bound to the active LAN IPv4
/// interface that shuts down automatically on expiry, after one completed download (configurable),
/// on user Stop, or on `stop()`.
public final class LANSharePlugin: NotchPlugin, FileDropReceiver {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.lan-share"),
    name: L10n.string("LAN Share"),
    shortName: L10n.string("Share"),
    summary: L10n.string(
      "Share a dropped file over local Wi-Fi via a temporary QR code and token-gated URL."),
    category: .productivity,
    systemImage: "qrcode",
    isEnabledByDefault: false,
    permissions: [.localNetwork],
    tabGroup: .files
  )

  private(set) var model: LANShareModel?
  private let services: LANShareServices

  #if os(macOS)
    public convenience init() {
      self.init(
        services: LANShareServices(
          serverFactory: { NetworkLANShareServer() },
          addressProvider: SystemLANShareAddressProvider(),
          qrRenderer: SystemLANShareQRRenderer(),
          fileOpener: SystemLANShareFileOpener(),
          tokenGenerator: { try LANShareToken.generate() },
          clock: .system,
          copyToClipboard: { text in
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
          }
        )
      )
    }
  #endif

  init(services: LANShareServices) {
    self.services = services
  }

  public var fileDropOffer: FileDropOffer {
    FileDropOffer(
      title: L10n.string("LAN Share"),
      systemImage: "qrcode",
      accepted: .anything,
      maximumFileCount: 1,
      requiresChooser: true
    )
  }

  public func start(context: PluginContext) {
    model = LANShareModel(context: context, services: services)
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
      model.map { AnyView(LANShareView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(LANShareSettingsView(model: $0)) }
    }
  #endif
}
