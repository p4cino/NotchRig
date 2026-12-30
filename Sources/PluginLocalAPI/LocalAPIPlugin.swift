import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Exposes a same-UID local Unix socket API and `notchctl` CLI to publish Live Activities.
public final class LocalAPIPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchrig.local-api"),
    name: L10n.string("Local API"),
    shortName: L10n.string("API"),
    summary: L10n.string("Publish Live Activities from scripts via a local Unix socket."),
    category: .communication,
    systemImage: "terminal",
    isEnabledByDefault: false,
    permissions: [],
    tabGroup: .tools
  )

  private(set) var coordinator: LocalAPICoordinator?
  private let socketPathProvider: () -> String
  private let serverFactory: (String) -> any LocalAPIServerControlling
  private let clock: LocalAPIClock

  public convenience init() {
    self.init(
      socketPathProvider: { LocalAPISocketPath.defaultPath() },
      serverFactory: { LocalAPISocketServer(path: $0) },
      clock: .system
    )
  }

  init(
    socketPathProvider: @escaping () -> String,
    serverFactory: @escaping (String) -> any LocalAPIServerControlling,
    clock: LocalAPIClock = .system
  ) {
    self.socketPathProvider = socketPathProvider
    self.serverFactory = serverFactory
    self.clock = clock
  }

  public func start(context: PluginContext) {
    let instance = LocalAPICoordinator(
      context: context,
      socketPath: socketPathProvider(),
      clock: clock,
      serverFactory: serverFactory
    )
    coordinator = instance
    instance.start()
  }

  public func stop() {
    coordinator?.stop()
    coordinator = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      coordinator.map { AnyView(LocalAPIView(coordinator: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      coordinator.map { AnyView(LocalAPISettingsView(coordinator: $0)) }
    }
  #endif
}
