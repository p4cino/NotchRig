#if os(macOS)
  import SwiftUI

  struct CloudUploadSettingsView: View {
    @Bindable var model: CloudUploadModel

    var body: some View {
      Picker(
        "Default destination",
        selection: Binding(
          get: { model.configuration.selectedProvider },
          set: { model.selectProvider($0) }
        )
      ) {
        ForEach(CloudProviderID.allCases) { provider in
          Text(provider.title).tag(provider)
        }
      }

      if let notice = model.notice {
        Text(notice)
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      ForEach(CloudProviderID.allCases) { provider in
        CloudUploadTokenSection(model: model, provider: provider)
      }

      Text(
        "Tokens are stored exclusively in the login Keychain and sent only to pinned HTTPS provider hosts. Uploads are limited to 100 MiB regular files (symlinks refused)."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }

  private struct CloudUploadTokenSection: View {
    let model: CloudUploadModel
    let provider: CloudProviderID
    @State private var token = ""

    private var isConfigured: Bool {
      model.configuration.configuredProviders.contains(provider)
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 4) {
        LabeledContent("\(provider.title) token") {
          SecureField("OAuth access token", text: $token, prompt: Text("Stored in the Keychain"))
            .labelsHidden()
          Button("Save") {
            let candidate = token
            Task {
              if await model.saveToken(candidate, for: provider) {
                token = ""
              }
            }
          }
          .disabled(token.isEmpty)
          Button("Remove", role: .destructive) {
            Task { await model.removeToken(for: provider) }
          }
          .disabled(!isConfigured)
        }
        Text(provider.permissionNote)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
  }
#endif
