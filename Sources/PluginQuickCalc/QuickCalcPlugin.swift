import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Instant offline math evaluator, unit converter, and static/optional-manual currency converter.
public final class QuickCalcPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchrig.quick-calc"),
    name: L10n.string("Quick Calc"),
    shortName: L10n.string("Calc"),
    summary: L10n.string(
      "Offline math evaluator, unit converter, and currency conversion with 1-click copy."),
    category: .productivity,
    systemImage: "function",
    isEnabledByDefault: false,
    permissions: [],
    tabGroup: .tools
  )

  private(set) var model: QuickCalcModel?
  private let makeServices: @MainActor () -> QuickCalcServices

  init(services makeServices: @escaping @MainActor () -> QuickCalcServices) {
    self.makeServices = makeServices
  }

  public func start(context: PluginContext) {
    model = QuickCalcModel(context: context, services: makeServices())
  }

  public func stop() {
    model?.stop()
    model = nil
  }

  #if os(macOS)
    public convenience init() {
      self.init(services: { .system() })
    }

    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(QuickCalcView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(QuickCalcSettingsView(model: $0)) }
    }
  #endif
}
