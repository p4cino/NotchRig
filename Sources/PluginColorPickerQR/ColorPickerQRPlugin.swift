import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Offline screen eyedropper with HEX/RGB/HSL formatting, WCAG contrast, swatch history,
/// and Vision-based on-screen QR code scanner.
public final class ColorPickerQRPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchrig.colorpickerqr"),
    name: L10n.string("Color & QR"),
    shortName: L10n.string("Color"),
    summary: L10n.string(
      "Pick screen colors (HEX/RGB/HSL, WCAG contrast) and scan QR codes offline."),
    category: .productivity,
    systemImage: "eyedropper.halffull",
    isEnabledByDefault: false,
    permissions: [.screenRecording],
    tabGroup: .tools
  )

  public enum CommandKey {
    public static let pickColor = "pick-color"
    public static let scanQR = "scan-qr"
    public static let copyHex = "copy-hex"
  }

  private(set) var model: ColorPickerQRModel?
  private let makeServices: @MainActor () -> ColorPickerQRServices

  init(services makeServices: @escaping @MainActor () -> ColorPickerQRServices) {
    self.makeServices = makeServices
  }

  public func start(context: PluginContext) {
    model = ColorPickerQRModel(context: context, services: makeServices())
  }

  public func stop() {
    model?.stop()
    model = nil
  }

  #if os(macOS)
    public convenience init() {
      self.init(services: {
        ColorPickerQRServices(
          pasteboard: MacColorPickerQRPasteboardWriter(),
          sampler: MacColorSampler(),
          permissionPrompt: MacScreenCapturePermissionPrompt(),
          scanner: MacScreenQRScanner(),
          urlOpener: MacColorPickerQRURLOpener()
        )
      })
    }

    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(ColorPickerQRView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(ColorPickerQRSettingsView(model: $0)) }
    }
  #endif
}
