import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Snaps the focused window into halves, quarters, maximize, or center across displays.
public final class WindowSnappingPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchrig.window-snapping"),
    name: L10n.string("Window Snapping"),
    shortName: L10n.string("Snap"),
    summary: L10n.string("Snap windows to halves, quarters, center, or maximize across displays."),
    category: .system,
    systemImage: "uiwindow.split.2x1",
    isEnabledByDefault: false,
    permissions: [.accessibility],
    tabGroup: .system
  )

  private(set) var model: WindowSnappingModel?
  private let snapper: any WindowSnapper
  private let permissions: any WindowSnapPermissionClient
  private let dragWatcher: any DragToTopWatcher

  #if os(macOS)
    public convenience init() {
      self.init(
        snapper: SystemWindowSnapper(),
        permissions: SystemWindowSnapPermissionClient(),
        dragWatcher: SystemDragToTopWatcher(snapper: SystemWindowSnapper())
      )
    }
  #endif

  init(
    snapper: any WindowSnapper,
    permissions: any WindowSnapPermissionClient,
    dragWatcher: any DragToTopWatcher
  ) {
    self.snapper = snapper
    self.permissions = permissions
    self.dragWatcher = dragWatcher
  }

  public func start(context: PluginContext) {
    model = WindowSnappingModel(
      context: context,
      snapper: snapper,
      permissions: permissions,
      dragWatcher: dragWatcher
    )
  }

  public func stop() {
    model?.stop()
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(WindowSnappingView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(WindowSnappingSettingsView(model: $0)) }
    }
  #endif
}
