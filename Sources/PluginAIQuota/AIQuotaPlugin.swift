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
///
/// A second section, Usage, shows tokens and cost per day and model from the logs that AI tools
/// keep on this Mac. It reads nothing until the user turns it on. See `AIUsageModel`.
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
  private let usageService: UsageService?
  private let usageCalendar: @Sendable () -> Calendar

  #if os(macOS)
    public convenience init() {
      self.init(
        keychain: SystemKeychain(), makeProvider: LiveProviders.factory, clock: .system,
        usageService: LiveUsage.service())
    }
  #endif

  init(
    keychain: any KeychainStore,
    makeProvider: @escaping AIQuotaModel.ProviderFactory,
    clock: QuotaClock,
    usageService: UsageService? = nil,
    usageCalendar: @escaping @Sendable () -> Calendar = { Calendar.autoupdatingCurrent }
  ) {
    self.keychain = keychain
    self.makeProvider = makeProvider
    self.clock = clock
    self.usageService = usageService
    self.usageCalendar = usageCalendar
  }

  public func start(context: PluginContext) {
    let model = AIQuotaModel(
      context: context, keychain: keychain, makeProvider: makeProvider, clock: clock,
      usageService: usageService, usageCalendar: usageCalendar)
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
