#if os(macOS)
  import AppKit
  import NotchPluginSDK
  import SwiftUI

  struct PendingTrustApproval: Identifiable {
    let plugin: ExternalPluginSupervisor.ManagedPlugin
    let expectedSHA256: String

    var id: PluginID { plugin.id }

    static func sanitizedDisplayPath(_ path: String) -> String {
      let cleaned = path.unicodeScalars.filter { scalar in
        !CharacterSet.controlCharacters.contains(scalar)
          && !scalar.properties.isBidiControl
          && scalar.properties.generalCategory != .format
          && scalar.properties.generalCategory != .lineSeparator
          && scalar.properties.generalCategory != .paragraphSeparator
      }
      let result = String(String.UnicodeScalarView(cleaned))
      return result.count > 160 ? "…" + String(result.suffix(159)) : result
    }
  }

  struct ExternalPluginsSettingsSection: View {
    let externalPlugins: ExternalPluginSupervisor
    let filtered: [ExternalPluginSupervisor.ManagedPlugin]
    let isSearching: Bool
    let hasExternalContent: Bool
    let toggleAnimation: Animation?
    @Binding var expansion: PluginSettingsExpansionState
    @Binding var pendingTrust: PendingTrustApproval?
    @Binding var isCatalogExpanded: Bool
    let catalogStore: ExternalPluginCatalogStore

    var body: some View {
      let isExpanded = expansion.isExternalSectionExpanded(
        isSearching: isSearching, hasExternalContent: hasExternalContent)
      return Section {
        Button {
          withAnimation(toggleAnimation) {
            expansion.toggleExternal(hasExternalContent: hasExternalContent)
          }
        } label: {
          PluginSectionHeader(
            title: NotchStrings.string("External Plugins"),
            systemImage: "puzzlepiece.extension",
            countText: "\(externalPlugins.managedPlugins.count)",
            isExpanded: isExpanded
          )
        }
        .buttonStyle(.plain)
        .contentShape(.rect)
        .disabled(isSearching)
        .accessibilityIdentifier("settings.plugins.external")

        if isExpanded {
          HStack {
            Button(NotchStrings.string("Open Plugins Folder")) {
              openPluginsFolder()
            }
            .accessibilityIdentifier("settings.externalPlugins.openFolder")
            Button(NotchStrings.string("Rescan")) {
              externalPlugins.rescan()
            }
            .accessibilityIdentifier("settings.externalPlugins.rescan")
            Spacer()
          }
          Text(
            NotchStrings.string(
              "External .notchplugin bundles run out-of-process and stay disabled until you "
                + "explicitly trust their executable SHA-256 digest.")
          )
          .font(.footnote)
          .foregroundStyle(.secondary)

          if let trustError = externalPlugins.lastTrustError {
            Label(trustError, systemImage: "exclamationmark.octagon.fill")
              .font(.footnote)
              .foregroundStyle(.red)
          }

          if filtered.isEmpty && externalPlugins.discoveryErrors.isEmpty {
            Text(NotchStrings.string("No external plugins found."))
              .font(.footnote)
              .foregroundStyle(.secondary)
          } else {
            ForEach(filtered) { item in
              externalRow(for: item)
                .id(item.id)
            }
            ForEach(externalPlugins.discoveryErrors) { error in
              VStack(alignment: .leading, spacing: 2) {
                Label(error.bundleName, systemImage: "exclamationmark.triangle.fill")
                  .foregroundStyle(.orange)
                Text(error.message)
                  .font(.footnote)
                  .foregroundStyle(.secondary)
              }
            }
          }

          CommunityCatalogSettingsSection(
            externalPlugins: externalPlugins,
            catalogStore: catalogStore,
            isExpanded: $isCatalogExpanded
          )
        }
      }
    }

    @ViewBuilder
    private func externalRow(for item: ExternalPluginSupervisor.ManagedPlugin) -> some View {
      let digestPrefix = String(item.discovered.executableSHA256.prefix(12))
      let isTrustedForCurrent: Bool = {
        if case .trusted = item.trustStatus { return true }
        return false
      }()
      let isEnabledBinding = Binding<Bool>(
        get: {
          if case .trusted(let record) = item.trustStatus { return record.isEnabled }
          return false
        },
        set: { enabled in
          externalPlugins.setEnabled(enabled, for: item.id)
        }
      )

      VStack(alignment: .leading, spacing: 4) {
        Toggle(isOn: isEnabledBinding) {
          Label(item.manifest.name, systemImage: item.manifest.systemImage)
          Text(item.manifest.summary)
        }
        .disabled(!isTrustedForCurrent)

        HStack(spacing: 10) {
          Text(
            verbatim: NotchStrings.format(
              "v%@ · SDK %@", item.discovered.manifest.version,
              item.discovered.manifest.sdkVersion)
          )
          .font(.caption)
          .foregroundStyle(.secondary)
          Text(verbatim: NotchStrings.format("SHA-256: %@…", digestPrefix))
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
          Spacer()
          trustStatusLabel(for: item.trustStatus)
        }

        if !item.manifest.permissions.isEmpty {
          LabeledContent(NotchStrings.string("May ask for"), value: permissionList(item.manifest))
            .font(.footnote)
        }

        runtimeStatusView(for: item.runtimeState)

        if item.runtimeState == .running {
          let schema = externalPlugins.settingsSchema(for: item.id)
          if !schema.isEmpty {
            externalSettingsControls(for: item.id, schema: schema)
          }
        }

        HStack(spacing: 8) {
          switch item.trustStatus {
          case .untrusted:
            Button(NotchStrings.string("Trust & Enable…")) {
              pendingTrust = PendingTrustApproval(
                plugin: item, expectedSHA256: item.discovered.executableSHA256)
            }
          case .trustInvalidated:
            Button(NotchStrings.string("Re-approve & Enable…")) {
              pendingTrust = PendingTrustApproval(
                plugin: item, expectedSHA256: item.discovered.executableSHA256)
            }
            Button(NotchStrings.string("Revoke"), role: .destructive) {
              externalPlugins.revokeTrust(for: item.id)
            }
          case .trusted:
            Button(NotchStrings.string("Revoke"), role: .destructive) {
              externalPlugins.revokeTrust(for: item.id)
            }
          }
          Spacer()
        }
      }
    }

    @ViewBuilder
    private func trustStatusLabel(
      for status: ExternalPluginTrustStore.TrustStatus
    ) -> some View {
      switch status {
      case .untrusted:
        Text(NotchStrings.string("Untrusted"))
          .font(.caption.weight(.medium))
          .foregroundStyle(.secondary)
      case .trusted:
        Text(NotchStrings.string("Trusted"))
          .font(.caption.weight(.medium))
          .foregroundStyle(.green)
      case .trustInvalidated:
        Text(NotchStrings.string("Executable Changed — Re-approval Required"))
          .font(.caption.weight(.medium))
          .foregroundStyle(.orange)
      }
    }

    @ViewBuilder
    private func runtimeStatusView(
      for state: ExternalPluginSupervisor.RuntimeState
    ) -> some View {
      switch state {
      case .stopped:
        EmptyView()
      case .starting:
        Text(NotchStrings.string("Starting…"))
          .font(.footnote)
          .foregroundStyle(.secondary)
      case .running:
        Text(NotchStrings.string("Running in isolated process"))
          .font(.footnote)
          .foregroundStyle(.green)
      case .failed(let reason):
        Text(verbatim: NotchStrings.format("Failed: %@", reason))
          .font(.footnote)
          .foregroundStyle(.red)
      case .crashed(let exitCode, let reason):
        Text(verbatim: NotchStrings.format("Crashed (exit %d): %@", exitCode, reason))
          .font(.footnote)
          .foregroundStyle(.red)
      }
    }

    @ViewBuilder
    private func externalSettingsControls(
      for pluginID: PluginID,
      schema: [ExternalPluginMessage.SettingFieldPayload]
    ) -> some View {
      VStack(alignment: .leading, spacing: 6) {
        Text(NotchStrings.string("Settings"))
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
        ForEach(schema, id: \.key) { field in
          externalSettingRow(for: field, pluginID: pluginID)
        }
      }
      .padding(.top, 4)
    }

    @ViewBuilder
    private func externalSettingRow(
      for field: ExternalPluginMessage.SettingFieldPayload,
      pluginID: PluginID
    ) -> some View {
      let identifier = "settings.externalPlugins.\(pluginID.rawValue).setting.\(field.key)"
      switch field.kind {
      case .toggle(let defaultValue):
        Toggle(
          isOn: Binding(
            get: {
              if case .bool(let value) = externalPlugins.settingValue(
                forKey: field.key, pluginID: pluginID)
              {
                return value
              }
              return defaultValue
            },
            set: { newValue in
              externalPlugins.setSettingValue(
                .bool(newValue), forKey: field.key, pluginID: pluginID)
            }
          )
        ) {
          Text(field.title)
          if let summary = field.summary {
            Text(summary)
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        .accessibilityIdentifier(identifier)

      case .text(let defaultValue, let placeholder):
        LabeledContent {
          TextField(
            field.title,
            text: Binding(
              get: {
                if case .string(let value) = externalPlugins.settingValue(
                  forKey: field.key, pluginID: pluginID)
                {
                  return value
                }
                return defaultValue
              },
              set: { newValue in
                externalPlugins.setSettingValue(
                  .string(newValue), forKey: field.key, pluginID: pluginID)
              }
            ),
            prompt: placeholder.map(Text.init)
          )
          .labelsHidden()
          .textFieldStyle(.roundedBorder)
          .frame(maxWidth: 220)
          .accessibilityLabel(field.title)
          .accessibilityIdentifier(identifier)
        } label: {
          Text(field.title)
          if let summary = field.summary {
            Text(summary)
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }

      case .choice(let options, let defaultValue):
        Picker(
          selection: Binding(
            get: {
              if case .string(let value) = externalPlugins.settingValue(
                forKey: field.key, pluginID: pluginID),
                options.contains(value)
              {
                return value
              }
              return defaultValue
            },
            set: { newValue in
              externalPlugins.setSettingValue(
                .string(newValue), forKey: field.key, pluginID: pluginID)
            }
          )
        ) {
          ForEach(options, id: \.self) { option in
            Text(option).tag(option)
          }
        } label: {
          Text(field.title)
          if let summary = field.summary {
            Text(summary)
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        .accessibilityIdentifier(identifier)
      }
    }

    private func openPluginsFolder() {
      guard let url = externalPlugins.pluginsDirectory else { return }
      try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
      NSWorkspace.shared.open(url)
    }
  }
#endif
