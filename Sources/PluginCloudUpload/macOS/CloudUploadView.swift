#if os(macOS)
  import AppKit
  import NotchPluginSDK
  import SwiftUI

  struct CloudUploadView: View {
    @Bindable var model: CloudUploadModel

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Image(systemName: "icloud.and.arrow.up")
            .font(.title2)
          VStack(alignment: .leading, spacing: 2) {
            Text(L10n.string("Cloud Upload"))
              .font(.headline)
            Text(
              L10n.format(
                "Drop a file on the notch to upload to %@.",
                model.configuration.selectedProvider.title)
            )
            .font(.caption)
            .foregroundStyle(.secondary)
          }
          Spacer()
          Picker(
            L10n.string("Provider"),
            selection: Binding(
              get: { model.configuration.selectedProvider },
              set: { model.selectProvider($0) }
            )
          ) {
            ForEach(CloudProviderID.allCases) { provider in
              Text(provider.title).tag(provider)
            }
          }
          .labelsHidden()
          .frame(width: 120)
        }

        if model.isUploading {
          HStack {
            ProgressView()
              .controlSize(.small)
            Text(L10n.format("Uploading %@…", model.activeFileName ?? L10n.string("file")))
              .font(.callout)
              .lineLimit(1)
            Spacer()
            Button(L10n.string("Cancel")) {
              model.cancelUpload()
            }
          }
          .notchCard()
        } else if !model.hasConfiguredSelectedProvider {
          HStack {
            Image(systemName: "key")
              .foregroundStyle(.orange)
            Text(
              L10n.format(
                "Connect %@ in Settings › Plugins before uploading.",
                model.configuration.selectedProvider.title)
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            Spacer()
          }
          .notchCard()
        } else if let result = model.lastResult {
          HStack {
            VStack(alignment: .leading, spacing: 2) {
              Text(result.fileName)
                .font(.callout.weight(.medium))
                .lineLimit(1)
              Text(result.shareURL.absoluteString)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            }
            Spacer()
            Button(L10n.string("Copy Link")) {
              NSPasteboard.general.clearContents()
              NSPasteboard.general.setString(result.shareURL.absoluteString, forType: .string)
            }
            .buttonStyle(.notchProminent)
            Button(L10n.string("Open")) {
              NSWorkspace.shared.open(result.shareURL)
            }
          }
          .notchCard()
        }

        if let notice = model.notice {
          Text(notice)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(2)
        }
      }
      .padding(4)
    }
  }
#endif
