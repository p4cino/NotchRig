import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Mirrored webcam preview for checking your appearance before a call. The camera is on only
/// while the preview is on screen; see `CameraMirrorModel`.
public final class CameraMirrorPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchrig.camera-mirror"),
    name: L10n.string("Camera Mirror"),
    shortName: L10n.string("Mirror"),
    summary: L10n.string("Check how you look on camera before you join a call."),
    category: .communication,
    systemImage: "camera",
    isEnabledByDefault: false,
    permissions: [.camera],
    tabGroup: .calls
  )

  private(set) var model: CameraMirrorModel?
  private let source: any CameraSource
  private let open: @MainActor @Sendable (URL) -> Void

  init(source: any CameraSource, open: @escaping @MainActor @Sendable (URL) -> Void) {
    self.source = source
    self.open = open
  }

  public func start(context: PluginContext) {
    // Creating the model does not touch the camera; only the Start button does.
    model = CameraMirrorModel(context: context, source: source, open: open)
  }

  public func stop() {
    model?.shutDown()
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(CameraMirrorView(model: $0)) }
    }
  #endif
}
