#if os(macOS)
  import SwiftUI

  struct JiraSettingsView: View {
    @Bindable var model: JiraModel

    @State private var token = ""

    var body: some View {
      TextField("Site", text: $model.configuration.site, prompt: Text("example.atlassian.net"))
      TextField("Email", text: $model.configuration.email, prompt: Text("you@example.com"))
      LabeledContent("API token") {
        SecureField("API token", text: $token, prompt: Text("Stored in the Keychain"))
          .labelsHidden()
        Button("Save") {
          model.saveToken(token)
          token = ""
        }
        .disabled(token.isEmpty || model.configuration.account == nil)
        Button("Remove", role: .destructive, action: model.removeToken)
          .disabled(model.configuration.account == nil)
      }
      if let notice = model.notice {
        Text(notice)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      TextField(
        "Filter (JQL)", text: $model.configuration.jql, prompt: Text(JiraConfiguration.defaultJQL),
        axis: .vertical)
      Toggle(isOn: $model.configuration.transitionsOnRun) {
        Text("Change the ticket's status when a run starts")
        Text("Off by default. Notch Hub never changes a ticket otherwise.")
      }
      if model.configuration.transitionsOnRun {
        TextField("New status", text: $model.configuration.transitionName)
      }
    }
  }
#endif
