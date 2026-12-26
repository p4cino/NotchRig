import NotchPluginSDK

/// Records what happens to a plugin and exercises every host service.
@MainActor
final class Probe {
  var instancesCreated = 0
  var stopCount = 0
  var wasContextActiveInStop: Bool?
  var cancelledTasks = 0
  var shouldFailToStart = false
  var context: PluginContext?
  weak var plugin: ProbePlugin?
}

@MainActor
final class ProbePlugin: NotchPlugin {
  struct StartFailure: Error {}

  static let manifest = PluginManifest(
    id: PluginID("test.probe"),
    name: "Probe",
    summary: "Exercises the host.",
    category: .system,
    systemImage: "ant",
    permissions: [.camera]
  )

  private let probe: Probe
  private var context: PluginContext?

  init(probe: Probe) {
    self.probe = probe
    probe.instancesCreated += 1
    probe.plugin = self
  }

  func start(context: PluginContext) throws {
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

  func stop() {
    probe.stopCount += 1
    probe.wasContextActiveInStop = context?.isActive
  }
}

@MainActor
final class OptInPlugin: NotchPlugin {
  static let manifest = PluginManifest(
    id: PluginID("test.opt-in"),
    name: "Opt-in",
    summary: "Off by default.",
    category: .system,
    systemImage: "ant",
    isEnabledByDefault: false
  )

  func start(context: PluginContext) {}
  func stop() {}
}

extension LiveActivity {
  static func stub(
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
