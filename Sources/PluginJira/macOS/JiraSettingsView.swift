#if os(macOS)
  import SwiftUI

  struct JiraSettingsView: View {
    @Bindable var model: JiraModel

    /// Atlassian's page where a signed-in user creates and manages their own API tokens.
    private static let apiTokenHelpURL =
      URL(string: "https://id.atlassian.com/manage-profile/security/api-tokens")
      ?? URL(fileURLWithPath: "/")

    @State private var token = ""

    var body: some View {
      TextField(
        L10n.string("Site"), text: $model.configuration.site,
        prompt: Text("example.atlassian.net"))
      TextField(
        L10n.string("Email"), text: $model.configuration.email, prompt: Text("you@example.com"))
      LabeledContent(L10n.string("API token")) {
        SecureField(
          L10n.string("API token"), text: $token,
          prompt: Text(L10n.string("Stored in the Keychain"))
        )
        .labelsHidden()
        Button(L10n.string("Save")) {
          model.saveToken(token)
          token = ""
        }
        .disabled(token.isEmpty || model.configuration.account == nil)
        Button(L10n.string("Remove"), role: .destructive, action: model.removeToken)
          .disabled(model.configuration.account == nil)
      }
      Link(
        L10n.string("How to create an API token"),
        destination: Self.apiTokenHelpURL
      )
      .font(.caption)
      if let notice = model.notice {
        Text(notice)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      TextField(
        L10n.string("Filter (JQL)"), text: $model.configuration.jql,
        prompt: Text(JiraConfiguration.defaultJQL),
        axis: .vertical)
      Toggle(isOn: $model.configuration.transitionsOnRun) {
        Text(L10n.string("Change the ticket's status when a run starts"))
        Text(L10n.string("Off by default. Notch Hub never changes a ticket otherwise."))
      }
      if model.configuration.transitionsOnRun {
        TextField(L10n.string("New status"), text: $model.configuration.transitionName)
      }
    }
  }
#endif
