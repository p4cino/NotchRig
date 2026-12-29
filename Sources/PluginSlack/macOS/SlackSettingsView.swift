#if os(macOS)
  import SwiftUI

  struct SlackSettingsView: View {
    @Bindable var model: SlackModel
    @State private var token = ""

    var body: some View {
      LabeledContent(L10n.string("User token")) {
        SecureField(
          L10n.string("User token"), text: $token,
          prompt: Text(L10n.string("xoxp-… (stored in the Keychain)"))
        )
        .labelsHidden()
        Button(L10n.string("Save")) {
          // A rejected paste stays in the field, so the user can see and fix it.
          if model.saveToken(token) { token = "" }
        }
        .disabled(token.isEmpty)
        Button(L10n.string("Remove"), role: .destructive, action: model.removeToken)
          .disabled(!model.configuration.hasToken)
      }
      if let notice = model.notice {
        Text(notice)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      Text(
        L10n.string(
          "Create the token yourself: in api.slack.com/apps create an app for your workspace, add the user token scopes search:read, users:read, users.profile:write and users:write, install it and paste the “User OAuth Token”. Some workspaces forbid user tokens; then Slack refuses the request and nothing else is sent."
        )
      )
      .font(.caption)
      .foregroundStyle(.secondary)
      Toggle(isOn: $model.configuration.mentionAlertsEnabled) {
        Text(L10n.string("Alert me about new mentions"))
        Text(
          L10n.string(
            "Checks Slack every 2 minutes in the background and shows how many are new, never what they say. Off by default."
          )
        )
      }
      Toggle(isOn: $model.configuration.callStatusEnabled) {
        Text(L10n.string("Set my status during calls"))
        Text(
          L10n.string(
            "While the Meeting Status plugin sees a call, sets the status below, and clears the status when the call ends. A status you had before is not restored. Needs the Meeting Status plugin turned on. Off by default."
          )
        )
      }
      if model.configuration.callStatusEnabled {
        Picker(L10n.string("Status during calls"), selection: $model.configuration.callPresetID) {
          ForEach(model.configuration.presets) { preset in
            Text(verbatim: preset.name.isEmpty ? preset.text : preset.name).tag(Optional(preset.id))
          }
        }
      }
      ForEach($model.configuration.presets) { $preset in
        PresetEditor(preset: $preset) {
          model.configuration.presets.removeAll { $0.id == preset.id }
        }
      }
      Button(L10n.string("Add status preset"), systemImage: "plus") {
        model.configuration.presets.append(
          SlackStatusPreset(name: L10n.string("New preset"), text: "", emoji: ":speech_balloon:"))
      }
      .disabled(model.configuration.presets.count >= SlackConfiguration.maximumPresets)
    }
  }

  private struct PresetEditor: View {
    @Binding var preset: SlackStatusPreset
    let remove: () -> Void

    var body: some View {
      HStack {
        TextField(L10n.string("Name"), text: $preset.name, prompt: Text(L10n.string("Name")))
        TextField(
          L10n.string("Status"), text: $preset.text, prompt: Text(L10n.string("Status text")))
        TextField(L10n.string("Emoji"), text: $preset.emoji, prompt: Text(":palm_tree:"))
          .frame(maxWidth: 120)
        TextField(
          L10n.string("Minutes"), value: $preset.durationMinutes, format: .number,
          prompt: Text(L10n.string("Minutes"))
        )
        .frame(maxWidth: 70)
        Button(
          L10n.string("Remove preset"), systemImage: "minus.circle", role: .destructive,
          action: remove
        )
        .labelStyle(.iconOnly)
      }
    }
  }
#endif
