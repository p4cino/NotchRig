import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Runs pinned Apple Shortcuts directly via `/usr/bin/shortcuts` (no shell) from the expanded
/// notch or Command Palette, with a transient Live Activity while executing.
public final class ShortcutsPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.shortcuts"),
    name: L10n.string("Shortcuts"),
    summary: L10n.string("Run pinned Apple Shortcuts from the notch or Command Palette."),
    category: .productivity,
    systemImage: "command.square",
    isEnabledByDefault: false,
    permissions: [],
    tabGroup: .tools
  )

  public enum CommandKey {
    public static let refresh = "refresh-shortcuts"
    public static let cancelRunning = "cancel-running-shortcut"
  }

  private(set) var model: ShortcutsModel?
  private let makeRunner: @MainActor () -> any ShortcutsRunner

  init(runner makeRunner: @escaping @MainActor () -> any ShortcutsRunner) {
    self.makeRunner = makeRunner
  }

  public func start(context: PluginContext) {
    model = ShortcutsModel(context: context, runner: makeRunner())
  }

  public func stop() {
    model?.stop()
    model = nil
  }

  #if os(macOS)
    public convenience init() {
      self.init(runner: { ProcessShortcutsRunner() })
    }

    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(ShortcutsView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(ShortcutsSettingsView(model: $0)) }
    }
  #endif
}
