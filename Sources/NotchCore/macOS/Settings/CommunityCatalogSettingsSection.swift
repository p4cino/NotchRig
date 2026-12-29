#if os(macOS)
  import AppKit
  import NotchPluginSDK
  import SwiftUI

  struct CommunityCatalogSettingsSection: View {
    let externalPlugins: ExternalPluginSupervisor
    let catalogStore: ExternalPluginCatalogStore
    @Binding var isExpanded: Bool

    var body: some View {
      DisclosureGroup(
        NotchStrings.string("Community Catalog"),
        isExpanded: $isExpanded
      ) {
        VStack(alignment: .leading, spacing: 8) {
          HStack(spacing: 8) {
            Button(NotchStrings.string("Refresh Catalog")) {
              Task {
                await catalogStore.refresh()
              }
            }
            .disabled(catalogStore.isLoading)
            .accessibilityIdentifier("settings.externalPlugins.catalog.refresh")

            if catalogStore.isLoading {
              ProgressView()
                .controlSize(.small)
                .accessibilityLabel(NotchStrings.string("Loading catalog…"))
            }

            Spacer()
          }

          Text(
            NotchStrings.string(
              "Fetches Catalog/plugins.json from GitHub over HTTPS only when you click Refresh "
                + "Catalog. Never auto-installs or auto-trusts binaries.")
          )
          .font(.footnote)
          .foregroundStyle(.secondary)

          if let errorMessage = catalogStore.errorMessage {
            Label(errorMessage, systemImage: "exclamationmark.octagon.fill")
              .font(.footnote)
              .foregroundStyle(.red)
          }

          if let catalog = catalogStore.catalog {
            if catalog.plugins.isEmpty {
              Text(NotchStrings.string("No plugins listed in this catalog."))
                .font(.footnote)
                .foregroundStyle(.secondary)
            } else {
              ForEach(catalog.plugins) { entry in
                catalogEntryRow(for: entry)
              }
            }
          }
        }
        .padding(.top, 4)
      }
      .accessibilityIdentifier("settings.externalPlugins.catalog")
    }

    @ViewBuilder
    private func catalogEntryRow(for entry: ExternalPluginCatalog.Entry) -> some View {
      let isCompatible = entry.isCompatible(with: .current)
      let status = ExternalPluginCatalog.installStatus(
        for: entry, installed: externalPlugins.managedPlugins)

      VStack(alignment: .leading, spacing: 4) {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Label(entry.name, systemImage: entry.systemImage)
            .font(.subheadline.weight(.medium))
          Spacer()
          Text(verbatim: "v\(entry.version)")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }

        Text(entry.summary)
          .font(.caption)
          .foregroundStyle(.secondary)

        HStack(spacing: 8) {
          Text(verbatim: entry.author)
            .font(.caption)
            .foregroundStyle(.secondary)

          Text(
            isCompatible
              ? NotchStrings.format("SDK %@ compatible", entry.minSDKVersion)
              : NotchStrings.format("Requires SDK %@", entry.minSDKVersion)
          )
          .font(.caption.weight(.medium))
          .foregroundStyle(isCompatible ? .green : .orange)

          Spacer()

          catalogInstallStatusBadge(for: status)
        }

        if !entry.permissions.isEmpty {
          LabeledContent(
            NotchStrings.string("May ask for"),
            value: entry.permissions.map(\.displayName).sorted().formatted()
          )
          .font(.caption)
        }

        HStack {
          Button(NotchStrings.string("Open Repository")) {
            NSWorkspace.shared.open(entry.repositoryURL)
          }
          .controlSize(.small)
          Spacer()
        }
      }
      .padding(.vertical, 4)
    }

    @ViewBuilder
    private func catalogInstallStatusBadge(
      for status: ExternalPluginCatalog.InstallStatus
    ) -> some View {
      switch status {
      case .notInstalled:
        Text(NotchStrings.string("Not Installed"))
          .font(.caption.weight(.medium))
          .foregroundStyle(.secondary)
      case .installed(_, let trustStatus):
        switch trustStatus {
        case .trusted:
          Text(NotchStrings.string("Installed · Trusted"))
            .font(.caption.weight(.medium))
            .foregroundStyle(.green)
        case .untrusted:
          Text(NotchStrings.string("Installed · Untrusted"))
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
        case .trustInvalidated:
          Text(NotchStrings.string("Installed · Re-approval Required"))
            .font(.caption.weight(.medium))
            .foregroundStyle(.orange)
        }
      case .updateAvailable(let installedVersion, let catalogVersion):
        Text(
          NotchStrings.format("Update %@ → %@", installedVersion, catalogVersion)
        )
        .font(.caption.weight(.medium))
        .foregroundStyle(.blue)
      }
    }
  }
#endif
