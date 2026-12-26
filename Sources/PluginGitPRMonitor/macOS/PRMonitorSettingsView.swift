#if os(macOS)
  import SwiftUI

  struct PRMonitorSettingsView: View {
    @Bindable var model: PRMonitorModel

    @State private var token = ""

    var body: some View {
      LabeledContent("Token") {
        SecureField("GitHub token", text: $token, prompt: Text("Stored in the Keychain"))
          .labelsHidden()
        Button("Save") {
          model.saveToken(token)
          token = ""
        }
        .disabled(token.isEmpty)
        Button("Remove", role: .destructive, action: model.removeToken)
          .disabled(!model.configuration.isConnected)
      }
      Text(
        "A fine-grained or classic token that can read pull requests, checks and commit statuses. "
          + "Notch Hub only reads."
      )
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
      Toggle("Pull requests I opened", isOn: $model.configuration.includeAuthored)
      Toggle("Review requests for me", isOn: $model.configuration.includeReviewRequests)
      TextField(
        "Repositories", text: $model.configuration.repositories,
        prompt: Text("owner/name, owner/other — empty means all"), axis: .vertical)
      if !model.configuration.invalidRepositoryEntries.isEmpty {
        let ignored = model.configuration.invalidRepositoryEntries.joined(separator: ", ")
        Text("Ignored (not owner/name): \(ignored)")
          .font(.caption)
          .foregroundStyle(.orange)
      }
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
