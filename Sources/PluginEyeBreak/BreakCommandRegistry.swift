import NotchPluginSDK

/// Receives the Command Palette actions of one section of the plugin.
typealias BreakCommandSink = @MainActor ([PluginCommand]) -> Void

/// `PluginContext.setCommands` replaces every command of the plugin, so two models in one plugin
/// would erase each other's. The registry keeps each section's list and publishes the union. The
/// sinks hold the registry strongly (it only references the context, so there is no cycle).
@MainActor
final class BreakCommandRegistry {
  private let context: PluginContext
  private var eye: [PluginCommand] = []
  private var movement: [PluginCommand] = []

  init(context: PluginContext) {
    self.context = context
  }

  var eyeSink: BreakCommandSink {
    { commands in
      self.eye = commands
      self.publish()
    }
  }

  var movementSink: BreakCommandSink {
    { commands in
      self.movement = commands
      self.publish()
    }
  }

  private func publish() {
    context.setCommands(eye + movement)
  }
}
