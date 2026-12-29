import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// 100% offline translation and system dictionary lookup powered by Apple's native macOS 26+
/// `Translation` framework and Dictionary Services.
public final class TranslatePlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.translate"),
    name: L10n.string("Translate"),
    summary: L10n.string("Offline translation and dictionary lookup using Apple Translation."),
    category: .productivity,
    systemImage: "translate",
    isEnabledByDefault: false,
    permissions: [],
    tabGroup: .tools
  )

  public enum CommandKey {
    public static let openInput = "open-input"
    public static let translateClipboard = "translate-clipboard"
    public static let swapLanguages = "swap-languages"
  }

  private(set) var model: TranslateModel?
  private let makeServices: @MainActor () -> TranslateServices

  init(services makeServices: @escaping @MainActor () -> TranslateServices) {
    self.makeServices = makeServices
  }

  public func start(context: PluginContext) {
    model = TranslateModel(context: context, services: makeServices())
  }

  public func stop() {
    model?.stop()
    model = nil
  }

  #if os(macOS)
    public convenience init() {
      self.init(services: {
        TranslateServices(
          engine: AppleTranslationEngine(),
          dictionary: MacDictionaryLookup(),
          clipboard: MacTranslateClipboardReader(),
          pasteboard: MacTranslatePasteboardWriter(),
          inputPanel: MacTranslateInputPanelPresenter()
        )
      })
    }

    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(TranslateView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(TranslateSettingsView(model: $0)) }
    }
  #endif
}
