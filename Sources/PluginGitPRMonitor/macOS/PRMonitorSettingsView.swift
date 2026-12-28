#if os(macOS)
  import SwiftUI

  struct PRMonitorSettingsView: View {
    @Bindable var model: PRMonitorModel

    @State private var token = ""

    var body: some View {
      Picker("Provider", selection: $model.configuration.provider) {
        ForEach(PRProviderKind.allCases, id: \.self) { provider in
          Text(provider.title).tag(provider)
        }
      }
      .onChange(of: model.configuration.provider) { _, _ in
        token = ""
      }
      if model.configuration.provider == .gitlab {
        TextField(
          "GitLab URL", text: $model.configuration.gitlabBaseURL,
          prompt: Text(PRMonitorConfiguration.defaultGitLabBaseURL))
        if model.configuration.validatedGitLabBaseURL == nil {
          Text(PRMonitorError.invalidBaseURL.description(for: .gitlab))
            .font(.caption)
            .foregroundStyle(.orange)
        }
        Text(
          "Only contacts your configured GitLab host over HTTPS with your PAT; redirects refused"
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
      LabeledContent("Token") {
        SecureField(tokenLabel, text: $token, prompt: Text("Stored in the Keychain"))
          .labelsHidden()
        Button("Save") {
          model.saveToken(token)
          token = ""
        }
        .disabled(token.isEmpty)
        Button("Remove", role: .destructive, action: model.removeToken)
          .disabled(!model.configuration.isConnected)
      }
      Text(tokenHelpText)
        .font(.caption)
        .foregroundStyle(.secondary)
      if let notice = model.notice {
        Text(notice)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      Stepper(
        value: $model.configuration.refreshInterval,
        in: PRMonitorConfiguration.intervalRange,
        step: 30
      ) {
        Text(refreshLabel)
      }
      Toggle(authoredToggleLabel, isOn: $model.configuration.includeAuthored)
      Toggle("Review requests for me", isOn: $model.configuration.includeReviewRequests)
      TextField(
        repositoriesFieldLabel, text: $model.configuration.repositories,
        prompt: Text(repositoriesPrompt), axis: .vertical)
      if !model.configuration.invalidRepositoryEntries.isEmpty {
        let ignored = model.configuration.invalidRepositoryEntries.joined(separator: ", ")
        Text("Ignored (\(invalidRepositoriesLabel)): \(ignored)")
          .font(.caption)
          .foregroundStyle(.orange)
      }
    }

    private var isGitLab: Bool {
      model.configuration.provider == .gitlab
    }

    private var tokenLabel: String {
      isGitLab ? "GitLab token" : "GitHub token"
    }

    private var tokenHelpText: String {
      isGitLab
        ? "A personal access token with read_api scope. Notch Hub only reads."
        : "A fine-grained or classic token that can read pull requests, checks and commit statuses. "
          + "Notch Hub only reads."
    }

    private var authoredToggleLabel: String {
      isGitLab ? "Merge requests I opened" : "Pull requests I opened"
    }

    private var repositoriesFieldLabel: String {
      isGitLab ? "Projects" : "Repositories"
    }

    private var repositoriesPrompt: String {
      isGitLab
        ? "group/project, group/subgroup/project — empty means all"
        : "owner/name, owner/other — empty means all"
    }

    private var invalidRepositoriesLabel: String {
      isGitLab ? "not group/project" : "not owner/name"
    }

    private var refreshLabel: String {
      let seconds = model.configuration.refreshInterval
      if seconds >= 120, seconds % 60 == 0 {
        return "Refresh every \(seconds / 60) min"
      }
      return "Refresh every \(seconds) s"
    }
  }
#endif
