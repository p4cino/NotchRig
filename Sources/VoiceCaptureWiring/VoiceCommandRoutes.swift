import NotchCore
import NotchPluginSDK
import PluginBookmarks
import PluginKeepAwake
import PluginTimers
import PluginVoiceCapture

/// The command a voice intent performs in a sibling plugin, as a typed table.
///
/// Voice Capture may not import Timers, Bookmarks or Keep Awake, so it reaches them through the
/// Command Palette. Each key is a constant owned by the target plugin (`TimersPlugin.CommandKey`,
/// `BookmarksPlugin.CommandKey`, `KeepAwakePlugin.CommandKey`), so renaming one fails to compile
/// here. The `switch` statements are exhaustive: a new timer kind or Keep Awake action cannot ship
/// without a route. `VoiceCommandRoutesTests` checks that the target really registers each key.
@MainActor
public enum VoiceCommandRoutes {
  public static func timer(_ kind: VoiceTimerKind) -> ContributionID {
    let key =
      switch kind {
      case .focus: TimersPlugin.CommandKey.focusStart
      case .pomodoro: TimersPlugin.CommandKey.pomodoroStart
      }
    return ContributionID(plugin: TimersPlugin.manifest.id, key: key)
  }

  public static var saveBookmark: ContributionID {
    ContributionID(
      plugin: BookmarksPlugin.manifest.id, key: BookmarksPlugin.CommandKey.saveCurrentTab)
  }

  public static func keepAwake(_ action: VoiceKeepAwakeAction) -> ContributionID {
    let key =
      switch action {
      case .toggle: KeepAwakePlugin.CommandKey.toggle
      case .stop: KeepAwakePlugin.CommandKey.stop
      case .fifteenMinutes: KeepAwakePlugin.CommandKey.start15Minutes
      case .thirtyMinutes: KeepAwakePlugin.CommandKey.start30Minutes
      case .oneHour: KeepAwakePlugin.CommandKey.start1Hour
      case .indefinite: KeepAwakePlugin.CommandKey.startIndefinitely
      }
    return ContributionID(plugin: KeepAwakePlugin.manifest.id, key: key)
  }
}
