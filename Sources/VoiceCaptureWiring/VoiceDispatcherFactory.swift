import NotchCore
import NotchPluginSDK
import PluginBookmarks
import PluginKeepAwake
import PluginTasksPlanner
import PluginTimers
import PluginVoiceCapture

/// Builds the closure bridge that lets Voice Capture reach the plugins it may not import.
///
/// Tasks and notes go through `TaskCapture`; the timer, the bookmark and Keep Awake go through
/// `hub.commands.perform` with the keys of `VoiceCommandRoutes`. A disabled target answers
/// `unavailable(pluginName:)`. Every closure holds the hub weakly.
public enum VoiceDispatcherFactory {
  @MainActor
  public static func make(hub: NotchRig) -> VoicePluginDispatcher {
    VoicePluginDispatcher(
      addTask: { [weak hub] title, scheduledOn in
        guard
          let hub,
          let capture = hub.plugins.activePlugin(TasksPlannerPlugin.manifest.id)
            as? any TaskCapture
        else {
          return .unavailable(pluginName: TasksPlannerPlugin.manifest.name)
        }
        do {
          try capture.addTask(title: title, scheduledOn: scheduledOn)
          return .performed
        } catch {
          return .failed("Could not add task (\(error)).")
        }
      },
      addNote: { [weak hub] text in
        guard
          let hub,
          let capture = hub.plugins.activePlugin(TasksPlannerPlugin.manifest.id)
            as? any TaskCapture
        else {
          return .unavailable(pluginName: TasksPlannerPlugin.manifest.name)
        }
        do {
          try capture.addNote(text: text)
          return .performed
        } catch {
          return .failed("Could not save note (\(error)).")
        }
      },
      startTimer: { [weak hub] kind, durationMinutes in
        guard let hub else { return .unavailable(pluginName: TimersPlugin.manifest.name) }
        if kind == .focus, let minutes = durationMinutes {
          guard
            let plugin = hub.plugins.activePlugin(TimersPlugin.manifest.id) as? TimersPlugin,
            plugin.startFocus(durationMinutes: minutes)
          else {
            return .unavailable(pluginName: TimersPlugin.manifest.name)
          }
          return .performed
        }
        let performed = hub.commands.perform(VoiceCommandRoutes.timer(kind))
        return performed ? .performed : .unavailable(pluginName: TimersPlugin.manifest.name)
      },
      saveBookmark: { [weak hub] in
        guard let hub else { return .unavailable(pluginName: BookmarksPlugin.manifest.name) }
        let performed = hub.commands.perform(VoiceCommandRoutes.saveBookmark)
        return performed ? .performed : .unavailable(pluginName: BookmarksPlugin.manifest.name)
      },
      keepAwake: { [weak hub] action in
        guard let hub else { return .unavailable(pluginName: KeepAwakePlugin.manifest.name) }
        guard hub.plugins.activePlugin(KeepAwakePlugin.manifest.id) != nil else {
          return .unavailable(pluginName: KeepAwakePlugin.manifest.name)
        }
        let performed = hub.commands.perform(VoiceCommandRoutes.keepAwake(action))
        if !performed, action == .stop {
          return .failed("Keep Awake is not currently active.")
        }
        return performed ? .performed : .unavailable(pluginName: KeepAwakePlugin.manifest.name)
      }
    )
  }
}
