import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Fast command runner in the notch with direct argv parsing by default, opt-in shell mode,
/// bounded output capture, local command history, and clean process-group termination on `stop()`.
public final class NotchTerminalPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchrig.notch-terminal"),
    name: L10n.string("Notch Terminal"),
    shortName: L10n.string("Terminal"),
    summary: L10n.string("Run quick commands from the notch with history and 1-click output copy."),
    category: .developer,
    systemImage: "terminal",
    isEnabledByDefault: false,
    permissions: [],
    tabGroup: .devHub
  )

  private(set) var model: NotchTerminalModel?
  private let makeServices: @MainActor () -> TerminalServices

  init(services makeServices: @escaping @MainActor () -> TerminalServices) {
    self.makeServices = makeServices
  }

  public func start(context: PluginContext) {
    model = NotchTerminalModel(context: context, services: makeServices())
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
      model.map { AnyView(NotchTerminalView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(NotchTerminalSettingsView(model: $0)) }
    }
  #endif
}
