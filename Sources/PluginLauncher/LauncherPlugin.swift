import Foundation
import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Search installed applications, local files, System Settings panes, and clipboard text snippets
/// from the notch, the Command Palette, or an optional opt-in Carbon global shortcut.
///
/// Declares zero macOS permissions and triggers zero prompts or filesystem scans at `start()`.
public final class LauncherPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.launcher"),
    name: L10n.string("Launcher"),
    shortName: L10n.string("Launcher"),
    summary: L10n.string("Search apps, files, System Settings, and text snippets locally."),
    category: .productivity,
    systemImage: "magnifyingglass",
    isEnabledByDefault: true,
    permissions: []
  )

  private(set) var model: LauncherModel?
  private let makeServices: @MainActor () -> LauncherServices

  init(services makeServices: @escaping @MainActor () -> LauncherServices) {
    self.makeServices = makeServices
  }

  public func start(context: PluginContext) {
    model = LauncherModel(context: context, services: makeServices())
  }

  public func stop() {
    model?.stop()
    model = nil
  }

  #if os(macOS)
    public convenience init() {
      self.init(services: {
        LauncherServices(
          snippetStore: FileSnippetStore(),
          applicationIndex: MacApplicationIndexProvider(),
          fileSearch: MacFileSearchProvider(),
          opener: MacLauncherOpener(),
          presenter: LauncherPanelPresenter(),
          hotkeyRegistrar: CarbonLauncherHotkeyRegistrar(),
          now: { Date() },
          makeID: { UUID() }
        )
      })
    }

    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(LauncherView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(LauncherSettingsView(model: $0)) }
    }
  #endif
}
