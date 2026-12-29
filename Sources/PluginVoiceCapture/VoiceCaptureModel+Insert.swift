import Foundation
import NotchPluginSDK

// Command Palette entries and the Live Activity of the insert-into-active-app flow
// (`PLG-VOICE-06`). Kept apart from `VoiceCaptureModel.swift` so the two features merge cleanly.
extension VoiceCaptureModel {
  /// Warning that the clipboard could not be fully restored after a successful paste.
  func clipboardNoticeActivity(_ notice: String) -> LiveActivity {
    LiveActivity(
      key: Self.activityKey,
      title: L10n.string("Clipboard"),
      systemImage: "exclamationmark.triangle.fill",
      content: .text(notice),
      priority: .standard
    )
  }

  func insertionActivity() -> LiveActivity {
    let name = insertion.targetName ?? L10n.string("the active app")
    var title = L10n.string("Dictation ready")
    var image = "text.cursor"
    var text = L10n.format("Insert into %@", name)
    var priority = LiveActivityPriority.standard
    var action: LiveActivity.Action? = LiveActivity.Action(
      title: L10n.string("Insert"), commandKey: "voice.insert")

    switch insertion.state {
    case .idle, .inserted:
      break
    case .requestingPermission, .inserting:
      title = L10n.string("Inserting")
      text = L10n.string("Inserting…")
      action = nil
    case .needsConfirmation(let current):
      title = L10n.string("Target changed")
      image = "exclamationmark.triangle.fill"
      text = L10n.format("Insert into %@ instead?", current.name)
      priority = .timeSensitive
      action = LiveActivity.Action(
        title: L10n.string("Insert anyway"), commandKey: "voice.insert.confirm")
    case .failed(let error):
      title = L10n.string("Dictation not inserted")
      image = "exclamationmark.triangle.fill"
      text = error.userMessage
      if error.offersAccessibilitySettings {
        action = LiveActivity.Action(
          title: L10n.string("Open Settings"), commandKey: "voice.insert.settings")
      }
    }

    return LiveActivity(
      key: Self.activityKey,
      title: title,
      systemImage: image,
      content: .text(text),
      priority: priority,
      action: action
    )
  }

  func insertionCommands() -> [PluginCommand] {
    guard insertion.hasPending else { return [] }
    var commands = [
      PluginCommand(
        key: "voice.insert",
        title: L10n.string("Insert Dictation into Active App"),
        keywords: ["voice", "insert", "dictation", "type", "wstaw"],
        systemImage: "text.insert"
      ) { [weak self] in
        self?.insertion.insert()
      }
    ]
    if case .needsConfirmation(let current) = insertion.state {
      let targetName = current.name
      commands.append(
        PluginCommand(
          key: "voice.insert.confirm",
          title: L10n.format("Insert Dictation into %@", targetName),
          keywords: ["voice", "insert", "confirm", "target"],
          systemImage: "checkmark.circle"
        ) { [weak self] in
          self?.insertion.confirmChangedTarget()
        })
    }
    if case .failed(let error) = insertion.state, error.offersAccessibilitySettings {
      commands.append(
        PluginCommand(
          key: "voice.insert.settings",
          title: L10n.string("Open Accessibility Settings"),
          keywords: ["voice", "accessibility", "permission", "settings"],
          systemImage: "gearshape"
        ) { [weak self] in
          self?.insertion.openAccessibilitySettings()
        })
    }
    commands.append(
      PluginCommand(
        key: "voice.insert.discard",
        title: L10n.string("Discard Dictation"),
        keywords: ["voice", "discard", "dictation", "cancel"],
        systemImage: "xmark"
      ) { [weak self] in
        self?.insertion.discard()
      })
    return commands
  }
}
