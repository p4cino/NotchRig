#if os(macOS)
  import SwiftUI

  struct PRMonitorSettingsView: View {
    @Bindable var model: PRMonitorModel

    @State private var token = ""

    var body: some View {
      Picker(L10n.string("Provider"), selection: $model.configuration.provider) {
        ForEach(PRProviderKind.allCases, id: \.self) { provider in
          Text(provider.title).tag(provider)
        }
      }
      .onChange(of: model.configuration.provider) { _, _ in
        token = ""
      }
      if model.configuration.provider == .gitlab {
        TextField(
          L10n.string("GitLab URL"), text: $model.configuration.gitlabBaseURL,
          prompt: Text(PRMonitorConfiguration.defaultGitLabBaseURL))
        if model.configuration.validatedGitLabBaseURL == nil {
          Text(PRMonitorError.invalidBaseURL.description(for: .gitlab))
            .font(.caption)
            .foregroundStyle(.orange)
        }
        Text(
          L10n.string(
            "Only contacts your configured GitLab host over HTTPS with your PAT; redirects refused"
          )
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
      LabeledContent(L10n.string("Token")) {
        SecureField(tokenLabel, text: $token, prompt: Text(L10n.string("Stored in the Keychain")))
          .labelsHidden()
        Button(L10n.string("Save")) {
          model.saveToken(token)
          token = ""
        }
        .disabled(token.isEmpty)
        Button(L10n.string("Remove"), role: .destructive, action: model.removeToken)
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
      Toggle(
        L10n.string("Review requests for me"), isOn: $model.configuration.includeReviewRequests)
      TextField(
        repositoriesFieldLabel, text: $model.configuration.repositories,
        prompt: Text(repositoriesPrompt), axis: .vertical)
      if !model.configuration.invalidRepositoryEntries.isEmpty {
        let ignored = model.configuration.invalidRepositoryEntries.joined(separator: ", ")
        Text(L10n.format("Ignored (%1$@): %2$@", invalidRepositoriesLabel, ignored))
          .font(.caption)
          .foregroundStyle(.orange)
      }
    }

    private var isGitLab: Bool {
      model.configuration.provider == .gitlab
    }

    private var tokenLabel: String {
      isGitLab ? L10n.string("GitLab token") : L10n.string("GitHub token")
    }

    private var tokenHelpText: String {
      isGitLab
        ? L10n.string("A personal access token with read_api scope. Notch Hub only reads.")
        : L10n.string(
          "A fine-grained or classic token that can read pull requests, checks and commit statuses. Notch Hub only reads."
        )
    }

    private var authoredToggleLabel: String {
      isGitLab ? L10n.string("Merge requests I opened") : L10n.string("Pull requests I opened")
    }

    private var repositoriesFieldLabel: String {
      isGitLab ? L10n.string("Projects") : L10n.string("Repositories")
    }

    private var repositoriesPrompt: String {
      isGitLab
        ? L10n.string("group/project, group/subgroup/project — empty means all")
        : L10n.string("owner/name, owner/other — empty means all")
    }

    private var invalidRepositoriesLabel: String {
      isGitLab ? L10n.string("not group/project") : L10n.string("not owner/name")
    }

    private var refreshLabel: String {
      let seconds = model.configuration.refreshInterval
      if seconds >= 120, seconds % 60 == 0 {
        return L10n.format("Refresh every %lld min", seconds / 60)
      }
      return L10n.format("Refresh every %lld s", seconds)
    }
  }
#endif
