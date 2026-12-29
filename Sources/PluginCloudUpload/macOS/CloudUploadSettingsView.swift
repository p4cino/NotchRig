#if os(macOS)
  import SwiftUI

  struct CloudUploadSettingsView: View {
    @Bindable var model: CloudUploadModel

    var body: some View {
      Picker(
        L10n.string("Default destination"),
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
        CloudUploadProviderSection(model: model, provider: provider)
      }

      Text(
        L10n.string(
          "Sign-in uses your own OAuth client: nothing is shared with the app's author, no client secret is built in, and the browser opens only when you press Connect. Tokens are stored exclusively in the login Keychain and sent only to pinned HTTPS provider hosts. Uploads are limited to 100 MiB regular files (symlinks refused)."
        )
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }

  private struct CloudUploadProviderSection: View {
    @Bindable var model: CloudUploadModel
    let provider: CloudProviderID
    @State private var clientID = ""
    @State private var clientSecret = ""

    private var isConnected: Bool {
      model.configuration.oauthConnectedProviders.contains(provider)
    }

    private var isConnecting: Bool { model.connectingProvider == provider }

    var body: some View {
      VStack(alignment: .leading, spacing: 6) {
        Text(provider.title)
          .font(.subheadline.weight(.semibold))
        LabeledContent(L10n.string("Client ID")) {
          TextField(L10n.string("Your own OAuth client ID"), text: $clientID)
            .labelsHidden()
            .autocorrectionDisabled()
        }
        if provider.acceptsOAuthClientSecret {
          LabeledContent(L10n.string("Client secret")) {
            SecureField(
              L10n.string("Optional"), text: $clientSecret,
              prompt: Text(L10n.string("Stored in the Keychain"))
            )
            .labelsHidden()
          }
        }
        HStack {
          if isConnecting {
            ProgressView()
              .controlSize(.small)
            Text(L10n.string("Waiting for the browser…"))
              .font(.caption)
            Button(L10n.string("Cancel")) { model.cancelConnect() }
          } else {
            Button(
              isConnected ? L10n.string("Reconnect") : L10n.format("Connect %@", provider.title)
            ) {
              model.connect(provider, clientID: clientID, clientSecret: clientSecret)
              clientSecret = ""
            }
            .disabled(clientID.isEmpty || model.isUploading || model.connectingProvider != nil)
            if isConnected {
              Button(L10n.string("Disconnect"), role: .destructive) {
                Task { await model.disconnect(provider) }
              }
              Label(L10n.string("Connected"), systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
            }
          }
        }
        Text(provider.oauthSetupNote)
          .font(.caption)
          .foregroundStyle(.secondary)
        DisclosureGroup(L10n.string("Paste an access token manually")) {
          CloudUploadTokenSection(model: model, provider: provider)
        }
        .font(.caption)
      }
      .onAppear {
        clientID = model.configuration.oauthClientID(for: provider) ?? ""
      }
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
        LabeledContent(L10n.format("%@ token", provider.title)) {
          SecureField(
            L10n.string("OAuth access token"), text: $token,
            prompt: Text(L10n.string("Stored in the Keychain"))
          )
          .labelsHidden()
          Button(L10n.string("Save")) {
            let candidate = token
            Task {
              if await model.saveToken(candidate, for: provider) {
                token = ""
              }
            }
          }
          .disabled(token.isEmpty)
          Button(L10n.string("Remove"), role: .destructive) {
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
