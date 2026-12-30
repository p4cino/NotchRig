import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// A script that scrolls beneath the camera, for calls and recordings.
///
/// It is drawn in the expanded notch, or in an optional panel beneath the camera that is hidden
/// from screen capture. Nothing leaves the Mac and no permission is needed. It takes no dropped
/// files.
public final class TeleprompterPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchrig.teleprompter"),
    name: L10n.string("Teleprompter"),
    shortName: L10n.string("Prompter"),
    summary: L10n.string(
      "A script that scrolls beneath the camera; its floating panel hides from screen sharing."),
    category: .communication,
    systemImage: "scroll",
    isEnabledByDefault: false,
    tabGroup: .calls
  )

  private(set) var model: TeleprompterModel?
  private let clock: TeleprompterClock
  private let makeStore: @MainActor () -> any TeleprompterScriptStore
  private let makePanel: @MainActor () -> any TeleprompterPanelPresenting

  public convenience init() {
    #if os(macOS)
      let panel: @MainActor () -> any TeleprompterPanelPresenting = {
        TeleprompterPanelController()
      }
    #else
      let panel: @MainActor () -> any TeleprompterPanelPresenting = { TeleprompterNoPanel() }
    #endif
    self.init(
      clock: .suspending, store: { FileTeleprompterScriptStore() }, panel: panel)
  }

  init(
    clock: TeleprompterClock,
    store: @escaping @MainActor () -> any TeleprompterScriptStore,
    panel: @escaping @MainActor () -> any TeleprompterPanelPresenting
  ) {
    self.clock = clock
    self.makeStore = store
    self.makePanel = panel
  }

  public func start(context: PluginContext) {
    model = TeleprompterModel(
      context: context, clock: clock, store: makeStore(), panel: makePanel())
  }

  public func stop() {
    model?.stop()
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(TeleprompterView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(TeleprompterSettingsView(model: $0)) }
    }
  #endif
}
