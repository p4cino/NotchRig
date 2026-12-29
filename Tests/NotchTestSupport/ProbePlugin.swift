import NotchPluginSDK

/// Records what happens to a plugin and exercises every host service.
@MainActor
public final class Probe {
  public var instancesCreated = 0
  public var stopCount = 0
  public var wasContextActiveInStop: Bool?
  public var cancelledTasks = 0
  public var shouldFailToStart = false
  public var context: PluginContext?
  public weak var plugin: ProbePlugin?

  public init() {}
}

@MainActor
public final class ProbePlugin: NotchPlugin {
  public struct StartFailure: Error {
    public init() {}
  }

  public static let manifest = PluginManifest(
    id: PluginID("test.probe"),
    name: "Probe",
    summary: "Exercises the host.",
    category: .system,
    systemImage: "ant",
    permissions: [.camera]
  )

  private let probe: Probe
  private var context: PluginContext?

  public init(probe: Probe) {
    self.probe = probe
    probe.instancesCreated += 1
    probe.plugin = self
  }

  public func start(context: PluginContext) throws {
    self.context = context
    probe.context = context
    context.publish(.stub("probe"))
    context.setCommands([PluginCommand(key: "probe", title: "Probe", systemImage: "ant") {}])
    context.run { [probe] in
      do {
        try await Task.sleep(for: .seconds(3600))
      } catch {
        probe.cancelledTasks += 1
      }
    }
    if probe.shouldFailToStart {
      throw StartFailure()
    }
  }

  public func stop() {
    probe.stopCount += 1
    probe.wasContextActiveInStop = context?.isActive
  }
}

@MainActor
public final class OptInPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("test.opt-in"),
    name: "Opt-in",
    summary: "Off by default.",
    category: .system,
    systemImage: "ant",
    isEnabledByDefault: false
  )

  public init() {}

  public func start(context: PluginContext) {}
  public func stop() {}
}

extension LiveActivity {
  public static func stub(
    _ key: String,
    priority: LiveActivityPriority = .standard,
    contexts: Set<SmartContext> = []
  ) -> Self {
    Self(
      key: key,
      title: key,
      systemImage: "ant",
      content: .text(key),
      priority: priority,
      relevantContexts: contexts
    )
  }
}
