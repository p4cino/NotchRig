#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  struct PluginSettingsView: View {
    let plugins: PluginRegistry
    let externalPlugins: ExternalPluginSupervisor

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var filter = ""
    @State private var expansion = PluginSettingsExpansionState()
    @State private var pendingTrust: PendingTrustApproval?
    @State private var isCatalogExpanded = false
    @State private var catalogStore: ExternalPluginCatalogStore

    init(plugins: PluginRegistry, externalPlugins: ExternalPluginSupervisor) {
      self.plugins = plugins
      self.externalPlugins = externalPlugins
      _catalogStore = State(
        initialValue: ExternalPluginCatalogStore(
          reservedIDsProvider: { Set(plugins.entries.map(\.id)) }
        )
      )
    }

    var body: some View {
      let query = trimmedFilter
      let isSearching = !query.isEmpty
      let visibleCategories = PluginCategory.allCases.filter {
        !entries(in: $0, query: query).isEmpty
      }
      let filteredExternal = filteredExternalPlugins(query: query)
      let hasExternalContent =
        !externalPlugins.managedPlugins.isEmpty || !externalPlugins.discoveryErrors.isEmpty
      let toggleAnimation: Animation? = reduceMotion ? nil : .snappy(duration: 0.22)
      let showExternalSection =
        !isSearching || !filteredExternal.isEmpty || !externalPlugins.discoveryErrors.isEmpty

      Form {
        Section {
          HStack(spacing: 8) {
            TextField(
              NotchStrings.string("Search"), text: $filter,
              prompt: Text(NotchStrings.string("Plugin name or description")))
            if !isSearching {
              let hasAnyExpanded = expansion.hasAnyExpanded(
                categories: visibleCategories, hasExternalContent: hasExternalContent)
              Button(
                hasAnyExpanded
                  ? NotchStrings.string("Collapse All")
                  : NotchStrings.string("Expand All")
              ) {
                withAnimation(toggleAnimation) {
                  if hasAnyExpanded {
                    expansion.collapseAll()
                  } else {
                    expansion.expandAll(categories: visibleCategories)
                  }
                }
              }
              .buttonStyle(.link)
              .controlSize(.small)
              .fixedSize()
              .accessibilityIdentifier("settings.plugins.toggleAll")
            }
          }
        }

        if isSearching && visibleCategories.isEmpty && filteredExternal.isEmpty
          && externalPlugins.discoveryErrors.isEmpty
        {
          Section {
            Text(NotchStrings.string("No matching plugins."))
              .foregroundStyle(.secondary)
          }
        }

        ForEach(visibleCategories, id: \.self) { category in
          let categoryEntries = entries(in: category, query: query)
          let isExpanded = expansion.isCategoryExpanded(category, isSearching: isSearching)
          let enabledCount = categoryEntries.count { plugins.isEnabled($0.id) }
          Section {
            Button {
              withAnimation(toggleAnimation) {
                expansion.toggleCategory(category)
              }
            } label: {
              PluginSectionHeader(
                title: category.displayName,
                systemImage: category.systemImage,
                countText: "\(enabledCount)/\(categoryEntries.count)",
                isExpanded: isExpanded
              )
            }
            .buttonStyle(.plain)
            .contentShape(.rect)
            .disabled(isSearching)
            .accessibilityIdentifier("settings.plugins.category.\(category.rawValue)")

            if isExpanded {
              ForEach(categoryEntries) { entry in
                pluginRow(for: entry, toggleAnimation: toggleAnimation)
              }
            }
          }
        }

        if showExternalSection {
          ExternalPluginsSettingsSection(
            externalPlugins: externalPlugins,
            filtered: filteredExternal,
            isSearching: isSearching,
            hasExternalContent: hasExternalContent,
            toggleAnimation: toggleAnimation,
            expansion: $expansion,
            pendingTrust: $pendingTrust,
            isCatalogExpanded: $isCatalogExpanded,
            catalogStore: catalogStore
          )
        }
      }
      .formStyle(.grouped)
      .confirmationDialog(
        NotchStrings.string("Trust and Enable External Plugin?"),
        isPresented: Binding(
          get: { pendingTrust != nil },
          set: { if !$0 { pendingTrust = nil } }
        ),
        presenting: pendingTrust
      ) { approval in
        Button(NotchStrings.string("Trust & Enable")) {
          _ = externalPlugins.trustAndEnable(
            approval.plugin.id, expectedSHA256: approval.expectedSHA256)
          pendingTrust = nil
        }
        Button(NotchStrings.string("Cancel"), role: .cancel) {
          pendingTrust = nil
        }
      } message: { approval in
        let item = approval.plugin
        let digestPrefix = String(approval.expectedSHA256.prefix(12))
        let permissions =
          item.manifest.permissions.isEmpty
          ? NotchStrings.string("None")
          : permissionList(item.manifest)
        let executablePath = PendingTrustApproval.sanitizedDisplayPath(
          item.discovered.executableURL.path)
        Text(
          NotchStrings.format(
            "\"%1$@\" (%2$@) will run in a separate process.\n\n"
              + "SDK version: %3$@\n"
              + "Executable: %4$@\n"
              + "Declared permissions: %5$@\n"
              + "Executable SHA-256: %6$@…\n\n"
              + "If the executable changes on disk, trust will be automatically invalidated and "
              + "disabled.",
            item.manifest.name, item.id.rawValue, item.discovered.manifest.sdkVersion,
            executablePath, permissions, digestPrefix)
        )
      }
    }

    private var trimmedFilter: String {
      filter.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func filteredExternalPlugins(query: String)
      -> [ExternalPluginSupervisor.ManagedPlugin]
    {
      externalPlugins.managedPlugins.filter { item in
        query.isEmpty
          || item.manifest.name.localizedStandardContains(query)
          || item.manifest.summary.localizedStandardContains(query)
          || item.id.rawValue.localizedStandardContains(query)
      }
    }

    private func entries(in category: PluginCategory, query: String) -> [PluginRegistry.Entry] {
      plugins.entries.filter { entry in
        let manifest = entry.manifest
        guard manifest.category == category else { return false }
        return query.isEmpty
          || manifest.name.localizedStandardContains(query)
          || manifest.summary.localizedStandardContains(query)
      }
    }

    @ViewBuilder
    private func pluginRow(
      for entry: PluginRegistry.Entry,
      toggleAnimation: Animation?
    ) -> some View {
      let settingsView = plugins.activePlugin(entry.id)?.makeSettingsView()
      let hasError: Bool =
        if case .failed = entry.state {
          true
        } else {
          false
        }
      let hasDetails = settingsView != nil || !entry.manifest.permissions.isEmpty || hasError

      if hasDetails {
        DisclosureGroup(
          isExpanded: pluginDisclosureBinding(
            for: entry.id, hasError: hasError, toggleAnimation: toggleAnimation)
        ) {
          if !entry.manifest.permissions.isEmpty {
            LabeledContent(
              NotchStrings.string("May ask for"), value: permissionList(entry.manifest))
          }
          if case .failed(let reason) = entry.state {
            LabeledContent(NotchStrings.format("Could not start: %@", reason)) {
              Button(NotchStrings.string("Try Again")) { plugins.setEnabled(true, for: entry.id) }
            }
          }
          if let settingsView {
            settingsView
          }
        } label: {
          pluginHeader(for: entry, hasError: hasError)
        }
      } else {
        pluginHeader(for: entry, hasError: false)
      }
    }

    private func pluginHeader(for entry: PluginRegistry.Entry, hasError: Bool) -> some View {
      HStack(spacing: 10) {
        Image(systemName: entry.manifest.systemImage)
          .frame(width: 18)
          .foregroundStyle(plugins.isEnabled(entry.id) ? .primary : .secondary)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 6) {
            Text(entry.manifest.name)
              .font(.body.weight(.medium))
            if hasError {
              Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            }
          }
          Text(entry.manifest.summary)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(2)
        }
        Spacer(minLength: 8)
        Toggle(entry.manifest.name, isOn: isEnabled(entry.id))
          .labelsHidden()
          .toggleStyle(.switch)
      }
    }

    private func pluginDisclosureBinding(
      for id: PluginID,
      hasError: Bool,
      toggleAnimation: Animation?
    ) -> Binding<Bool> {
      Binding(
        get: { expansion.isPluginExpanded(id, hasError: hasError) },
        set: { expanded in
          withAnimation(toggleAnimation) {
            expansion.setPluginExpanded(expanded, for: id)
          }
        }
      )
    }

    private func isEnabled(_ plugin: PluginID) -> Binding<Bool> {
      Binding {
        plugins.isEnabled(plugin)
      } set: {
        plugins.setEnabled($0, for: plugin)
      }
    }
  }

  struct PluginSectionHeader: View {
    let title: String
    let systemImage: String
    let countText: String
    let isExpanded: Bool

    var body: some View {
      HStack(spacing: 8) {
        Image(systemName: "chevron.right")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
          .rotationEffect(.degrees(isExpanded ? 90 : 0))
          .accessibilityHidden(true)
        Image(systemName: systemImage)
          .foregroundStyle(.secondary)
          .frame(width: 18)
          .accessibilityHidden(true)
        Text(title)
          .font(.headline)
        Spacer()
        Text(countText)
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
          .padding(.horizontal, 6)
          .padding(.vertical, 2)
          .background(.quaternary, in: .capsule)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(.rect)
    }
  }

  func permissionList(_ manifest: PluginManifest) -> String {
    manifest.permissions.map(\.displayName).sorted().formatted()
  }

  extension PluginCategory {
    fileprivate var displayName: String {
      switch self {
      case .communication: NotchStrings.string("Communication")
      case .developer: NotchStrings.string("Developer")
      case .media: NotchStrings.string("Media")
      case .productivity: NotchStrings.string("Productivity")
      case .system: NotchStrings.string("System")
      }
    }

    fileprivate var systemImage: String {
      switch self {
      case .communication: "bubble.left.and.bubble.right"
      case .developer: "hammer"
      case .media: "music.note"
      case .productivity: "checklist"
      case .system: "cpu"
      }
    }
  }

  extension PluginPermission {
    var displayName: String {
      switch self {
      case .accessibility: NotchStrings.string("Accessibility")
      case .audioCapture: NotchStrings.string("System Audio Recording")
      case .automation: NotchStrings.string("Automation")
      case .bluetooth: NotchStrings.string("Bluetooth")
      case .calendars: NotchStrings.string("Calendars")
      case .camera: NotchStrings.string("Camera")
      case .downloadsFolder: NotchStrings.string("Downloads Folder")
      case .keychain: NotchStrings.string("Keychain")
      case .localNetwork: NotchStrings.string("Local Network")
      case .location: NotchStrings.string("Location")
      case .microphone: NotchStrings.string("Microphone")
      case .notifications: NotchStrings.string("Notifications")
      case .reminders: NotchStrings.string("Reminders")
      case .screenRecording: NotchStrings.string("Screen Recording")
      case .speechRecognition: NotchStrings.string("Speech Recognition")
      }
    }
  }
#endif
