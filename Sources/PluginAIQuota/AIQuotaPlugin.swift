import NotchPluginSDK
import PluginKeychain

#if os(macOS)
  import SwiftUI
#endif

/// Usage of AI coding tools in one place: bars per provider, and a warning in the notch when a
/// limit is nearly used up.
///
/// Providers have no common API, so each one is its own source behind `QuotaProvider`, and the
/// providers without a legitimate source are listed as not supported. See `QuotaProviderCatalog`.
public final class AIQuotaPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.aiquota"),
    name: L10n.string("AI Quota"),
    shortName: L10n.string("AI Quota"),
    summary: L10n.string(
      "Usage and limits of your AI coding tools, with a warning before one runs out."),
    category: .developer,
    systemImage: "gauge.with.dots.needle.67percent",
    isEnabledByDefault: false,
    permissions: [.keychain],
    tabGroup: .devHub
  )

  private(set) var model: AIQuotaModel?
  private let keychain: any KeychainStore
  private let makeProvider: AIQuotaModel.ProviderFactory
  private let clock: QuotaClock

  #if os(macOS)
    public convenience init() {
      self.init(
        keychain: SystemKeychain(), makeProvider: LiveProviders.factory, clock: .system)
    }
  #endif

  init(
    keychain: any KeychainStore,
    makeProvider: @escaping AIQuotaModel.ProviderFactory,
    clock: QuotaClock
  ) {
    self.keychain = keychain
    self.makeProvider = makeProvider
    self.clock = clock
  }

  public func start(context: PluginContext) {
    let model = AIQuotaModel(
      context: context, keychain: keychain, makeProvider: makeProvider, clock: clock)
    self.model = model
    model.begin()
  }

  public func stop() {
    model?.shutDown()
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(AIQuotaView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(AIQuotaSettingsView(model: $0)) }
    }
  #endif
}
