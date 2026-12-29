#if os(macOS)
  import AppKit
  import NotchPluginSDK
  import SwiftUI

  /// The app's Settings window.
  public struct SettingsView<UpdatesContent: View>: View {
    private let hub: NotchHub
    private let updatesContent: UpdatesContent?

    public init(hub: NotchHub, @ViewBuilder updatesContent: () -> UpdatesContent) {
      self.hub = hub
      self.updatesContent = updatesContent()
    }

    public init(hub: NotchHub) where UpdatesContent == EmptyView {
      self.hub = hub
      self.updatesContent = nil
    }

    public var body: some View {
      TabView {
        Tab(NotchStrings.string("General"), systemImage: "gearshape") {
          GeneralSettingsView(hub: hub)
        }
        Tab(NotchStrings.string("Plugins"), systemImage: "puzzlepiece.extension") {
          PluginSettingsView(plugins: hub.plugins, externalPlugins: hub.externalPlugins)
        }
        if let updatesContent {
          Tab(NotchStrings.string("Updates"), systemImage: "arrow.triangle.2.circlepath") {
            updatesContent
          }
        }
      }
      .frame(width: 540, height: 520)
    }
  }

  private struct DisplayOption: Identifiable {
    let policy: DisplayPolicy
    let label: String

    var id: DisplayPolicy { policy }
  }

  private struct GeneralSettingsView: View {
    @Bindable private var settings: NotchSettings
    private let host: NotchHostModel
    private let launchAtLogin: LaunchAtLoginController
    private let globalShortcut: GlobalShortcutController
    private let activities: LiveActivityCoordinator
    private let hub: NotchHub

    init(hub: NotchHub) {
      self.hub = hub
      _settings = Bindable(hub.settings)
      host = hub.host
      launchAtLogin = hub.launchAtLogin
      globalShortcut = hub.globalShortcut
      activities = hub.activities
    }

    var body: some View {
      Form {
        welcomeSection
        startupSection
        appearanceSection
        displaySection
        PerDisplaySettingsSection(settings: settings, host: host, hub: hub)
        triggerSection
        commandPaletteSection
        activitiesSection
        privacySection
        focusSection
      }
      .formStyle(.grouped)
      .onAppear {
        launchAtLogin.refresh()
        if host.displays.isEmpty {
          host.displays = NSScreen.screens.compactMap(\.displayMetrics)
        }
      }
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      ) { _ in
        launchAtLogin.refresh()
      }
      .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) {
        _ in
        launchAtLogin.refresh()
      }
    }

    private var welcomeSection: some View {
      Section(NotchStrings.string("Welcome")) {
        HStack {
          Text(
            NotchStrings.string(
              "Pick plugins with a preset, as on first launch. Nothing is requested.")
          )
          .font(.footnote)
          .foregroundStyle(.secondary)
          Spacer()
          Button(NotchStrings.string("Choose Plugins…")) {
            hub.presentOnboarding()
          }
          .accessibilityIdentifier("settings.chooseOnboardingPlugins")
        }
      }
    }

    private var startupSection: some View {
      Section(NotchStrings.string("Startup")) {
        Toggle(NotchStrings.string("Launch at login"), isOn: launchAtLoginBinding)
          .disabled(!launchAtLogin.isAvailable)
          .accessibilityIdentifier("settings.launchAtLogin")
        switch launchAtLogin.status {
        case .requiresApproval:
          HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
              .foregroundStyle(.orange)
              .accessibilityHidden(true)
            Text(
              NotchStrings.string("Requires approval in System Settings › General › Login Items.")
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
            Spacer()
            Button(NotchStrings.string("Open Login Items…")) {
              launchAtLogin.openSystemSettings()
            }
            .accessibilityIdentifier("settings.openLoginItems")
          }
        case .notFound:
          Text(
            NotchStrings.string("Available when running Notch Hub from an installed app bundle.")
          )
          .font(.footnote)
          .foregroundStyle(.secondary)
        case .enabled, .notRegistered:
          EmptyView()
        }
        if let error = launchAtLogin.lastError {
          Text(error)
            .font(.footnote)
            .foregroundStyle(.red)
            .accessibilityLabel(NotchStrings.format("Launch at login error: %@", error))
        }
      }
    }

    private var appearanceSection: some View {
      Section(NotchStrings.string("Appearance")) {
        Picker(NotchStrings.string("Style"), selection: $settings.values.theme) {
          Text(NotchStrings.string("Liquid Glass")).tag(NotchTheme.liquidGlass)
          Text(NotchStrings.string("Classic Black")).tag(NotchTheme.classicBlack)
        }
        .accessibilityIdentifier("settings.theme")
        if usesLiquidGlass {
          glassDarknessSlider
        }
        Text(
          NotchStrings.string(
            "The compact notch stays black in both styles so the camera housing blends in.")
        )
        .font(.footnote)
        .foregroundStyle(.secondary)
      }
    }

    /// Whether the global theme or the override of any display is Liquid Glass.
    private var usesLiquidGlass: Bool {
      settings.values.theme == .liquidGlass
        || settings.values.displayConfigurations.values.contains { $0.theme == .liquidGlass }
    }

    /// Clear is the look of a macOS widget, Dark the near-black look the theme used to have.
    private var glassDarknessSlider: some View {
      let title = NotchStrings.string("Glass darkness")
      let percent = Int((settings.values.glassDarkness * 100).rounded())
      return LabeledContent(title) {
        HStack(spacing: 8) {
          Text(NotchStrings.string("Clear glass"))
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
          Slider(value: $settings.values.glassDarkness, in: NotchGlassStyle.darknessRange)
            .frame(maxWidth: 180)
            .accessibilityLabel(title)
            .accessibilityValue(NotchStrings.format("%lld percent", percent))
            .accessibilityIdentifier("settings.glassDarkness")
          Text(NotchStrings.string("Dark glass"))
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
      }
    }

    private var displaySection: some View {
      Section(NotchStrings.string("Display")) {
        Picker(NotchStrings.string("Show on"), selection: $settings.values.displayPolicy) {
          Text(NotchStrings.string("Active display")).tag(DisplayPolicy.followActiveDisplay)
          Text(NotchStrings.string("Built-in display")).tag(DisplayPolicy.builtInDisplay)
          Text(NotchStrings.string("Primary display")).tag(DisplayPolicy.primaryDisplay)
          if !displayOptions.isEmpty || disconnectedPinnedID != nil {
            Divider()
            ForEach(displayOptions) { option in
              Text(option.label).tag(option.policy)
            }
            if let pinnedID = disconnectedPinnedID {
              Text(NotchStrings.string("Disconnected display")).tag(DisplayPolicy.pinned(pinnedID))
            }
          }
        }
        .accessibilityIdentifier("settings.displayPolicy")
        if disconnectedPinnedID != nil {
          Text(
            NotchStrings.string(
              "The pinned display is disconnected. Showing on the primary display until it returns."
            )
          )
          .font(.footnote)
          .foregroundStyle(.secondary)
        }
      }
    }

    private var triggerSection: some View {
      Section(NotchStrings.string("Notch Trigger")) {
        Picker(NotchStrings.string("Open notch"), selection: $settings.values.triggerMode) {
          Text(NotchStrings.string("Hover and click")).tag(NotchTriggerMode.hoverAndClick)
          Text(NotchStrings.string("Click only")).tag(NotchTriggerMode.clickOnly)
        }
        .accessibilityIdentifier("settings.triggerMode")
        if settings.values.triggerMode == .hoverAndClick {
          delaySlider(
            title: NotchStrings.string("Hover open delay"),
            value: $settings.values.hoverOpenDelay,
            range: NotchSettings.hoverOpenDelayRange,
            step: 0.01,
            identifier: "settings.hoverOpenDelay"
          )
        }
        delaySlider(
          title: NotchStrings.string("Hover close delay"),
          value: $settings.values.hoverCloseDelay,
          range: NotchSettings.hoverCloseDelayRange,
          step: 0.05,
          identifier: "settings.hoverCloseDelay"
        )
        if settings.values.triggerMode == .clickOnly {
          Text(
            NotchStrings.string(
              "Hovering won't open the notch. Click it or open the Command Palette to expand.")
          )
          .font(.footnote)
          .foregroundStyle(.secondary)
        }
      }
    }

    private var commandPaletteSection: some View {
      Section(NotchStrings.string("Command Palette")) {
        ShortcutRecorderView(globalShortcut: globalShortcut)
      }
    }

    private var activitiesSection: some View {
      Section(NotchStrings.string("Live Activities")) {
        Stepper(
          NotchStrings.format(
            "Simultaneous Live Activities: %lld", settings.values.visibleActivityLimit),
          value: $settings.values.visibleActivityLimit,
          in: NotchSettings.visibleActivityLimits
        )
        .accessibilityIdentifier("settings.visibleActivityLimit")

        activityPriorityOrderControls
      }
    }

    @ViewBuilder
    private var activityPriorityOrderControls: some View {
      let order = settings.values.activityPriorityOrder
      let available = availablePriorityPlugins

      VStack(alignment: .leading, spacing: 8) {
        Text(NotchStrings.string("Priority Order"))
          .font(.subheadline.weight(.medium))
          .accessibilityIdentifier("settings.activityPriorityOrder.header")

        if order.isEmpty {
          Text(NotchStrings.string("Default order (most recently started first)."))
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("settings.activityPriorityOrder.empty")
        } else {
          VStack(spacing: 4) {
            ForEach(Array(order.enumerated()), id: \.element) { index, pluginID in
              priorityOrderRow(index: index, count: order.count, pluginID: pluginID)
            }
          }
          .accessibilityIdentifier("settings.activityPriorityOrder.list")
        }

        HStack(spacing: 8) {
          Menu(NotchStrings.string("Add Plugin…")) {
            ForEach(available) { entry in
              Button(entry.manifest.name) {
                addPriorityOrderItem(entry.id)
              }
              .accessibilityIdentifier("settings.activityPriorityOrder.add.\(entry.id.rawValue)")
            }
          }
          .disabled(available.isEmpty)
          .accessibilityIdentifier("settings.activityPriorityOrder.add")

          Spacer()

          Button(NotchStrings.string("Reset to Default")) {
            settings.values.activityPriorityOrder = []
          }
          .disabled(order.isEmpty)
          .accessibilityIdentifier("settings.activityPriorityOrder.reset")
        }

        Text(
          NotchStrings.string(
            "Higher plugins win ties when activities share the same priority and Smart Context "
              + "relevance. Critical activities and Focus filters always apply first.")
        )
        .font(.footnote)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("settings.activityPriorityOrder.footnote")
      }
      .padding(.top, 4)
    }

    private func priorityOrderRow(index: Int, count: Int, pluginID: PluginID) -> some View {
      let name = pluginDisplayName(for: pluginID)
      return HStack(spacing: 8) {
        Text("\(index + 1).")
          .monospacedDigit()
          .foregroundStyle(.secondary)
          .frame(width: 24, alignment: .trailing)
          .accessibilityHidden(true)

        Text(name)
          .lineLimit(1)
          .truncationMode(.tail)

        Spacer()

        Button {
          movePriorityOrderItem(at: index, offset: -1)
        } label: {
          Image(systemName: "arrow.up")
        }
        .buttonStyle(.borderless)
        .disabled(index == 0)
        .help(NotchStrings.string("Move Up"))
        .accessibilityLabel(NotchStrings.format("Move %@ up", name))
        .accessibilityIdentifier("settings.activityPriorityOrder.moveUp.\(pluginID.rawValue)")

        Button {
          movePriorityOrderItem(at: index, offset: 1)
        } label: {
          Image(systemName: "arrow.down")
        }
        .buttonStyle(.borderless)
        .disabled(index == count - 1)
        .help(NotchStrings.string("Move Down"))
        .accessibilityLabel(NotchStrings.format("Move %@ down", name))
        .accessibilityIdentifier("settings.activityPriorityOrder.moveDown.\(pluginID.rawValue)")

        Button(role: .destructive) {
          removePriorityOrderItem(pluginID)
        } label: {
          Image(systemName: "minus.circle")
        }
        .buttonStyle(.borderless)
        .help(NotchStrings.string("Remove"))
        .accessibilityLabel(NotchStrings.format("Remove %@ from priority order", name))
        .accessibilityIdentifier("settings.activityPriorityOrder.remove.\(pluginID.rawValue)")
      }
      .accessibilityIdentifier("settings.activityPriorityOrder.row.\(pluginID.rawValue)")
    }

    private var availablePriorityPlugins: [PluginRegistry.Entry] {
      guard
        settings.values.activityPriorityOrder.count < NotchSettings.maxActivityPriorityOrderCount
      else { return [] }
      let existing = Set(settings.values.activityPriorityOrder)
      return hub.plugins.entries
        .filter { !existing.contains($0.id) }
        .sorted {
          let comparison = $0.manifest.name.localizedStandardCompare($1.manifest.name)
          return comparison == .orderedSame
            ? $0.id.rawValue < $1.id.rawValue
            : comparison == .orderedAscending
        }
    }

    private func pluginDisplayName(for plugin: PluginID) -> String {
      hub.plugins.entries.first { $0.id == plugin }?.manifest.name ?? plugin.rawValue
    }

    private func movePriorityOrderItem(at index: Int, offset: Int) {
      var order = settings.values.activityPriorityOrder
      let destination = index + offset
      guard order.indices.contains(index), order.indices.contains(destination) else { return }
      order.swapAt(index, destination)
      settings.values.activityPriorityOrder = order
    }

    private func removePriorityOrderItem(_ plugin: PluginID) {
      settings.values.activityPriorityOrder.removeAll { $0 == plugin }
    }

    private func addPriorityOrderItem(_ plugin: PluginID) {
      guard !settings.values.activityPriorityOrder.contains(plugin) else { return }
      settings.values.activityPriorityOrder.append(plugin)
    }

    private var privacySection: some View {
      Section(NotchStrings.string("Privacy")) {
        Toggle(isOn: $settings.values.isHiddenFromScreenCapture) {
          Text(NotchStrings.string("Hide from screen capture"))
          Text(
            NotchStrings.string(
              "Applies to the notch and file drop panels. Best effort: macOS does not guarantee "
                + "that every capture tool respects this.")
          )
        }
        .accessibilityIdentifier("settings.hideFromScreenCapture")
      }
    }

    private var focusSection: some View {
      Section(NotchStrings.string("Focus Filters")) {
        LabeledContent(
          NotchStrings.string("Focus Filters"),
          value: activities.focusPolicy.isRestricted
            ? NotchStrings.string("Active") : NotchStrings.string("Off")
        )
        .accessibilityIdentifier("settings.focusFilterStatus")
        Text(
          NotchStrings.string(
            "Configure per-Focus plugin visibility and activity filtering in System Settings › Focus."
          )
        )
        .font(.footnote)
        .foregroundStyle(.secondary)
      }
    }

    private func delaySlider(
      title: String,
      value: Binding<TimeInterval>,
      range: ClosedRange<TimeInterval>,
      step: TimeInterval,
      identifier: String
    ) -> some View {
      let milliseconds = Int((value.wrappedValue * 1000).rounded())
      return LabeledContent(title) {
        HStack(spacing: 8) {
          Slider(value: value, in: range, step: step)
            .frame(maxWidth: 180)
            .accessibilityLabel(title)
            .accessibilityValue(NotchStrings.format("%lld milliseconds", milliseconds))
            .accessibilityIdentifier(identifier)
          Text(verbatim: NotchStrings.format("%lld ms", milliseconds))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .frame(width: 56, alignment: .trailing)
            .accessibilityHidden(true)
        }
      }
    }

    private var launchAtLoginBinding: Binding<Bool> {
      Binding {
        launchAtLogin.isEnabled
      } set: {
        launchAtLogin.setEnabled($0)
      }
    }

    private var displayOptions: [DisplayOption] {
      var counts: [String: Int] = [:]
      for display in host.displays {
        let base =
          display.name.isEmpty
          ? NotchStrings.format("Display %@", String(display.id)) : display.name
        counts[base, default: 0] += 1
      }
      var seen: [String: Int] = [:]
      return host.displays.map { display in
        let base =
          display.name.isEmpty
          ? NotchStrings.format("Display %@", String(display.id)) : display.name
        let total = counts[base] ?? 1
        let index = (seen[base] ?? 0) + 1
        seen[base] = index
        let label = total > 1 ? "\(base) (\(index))" : base
        return DisplayOption(policy: .pinned(display.stableID), label: label)
      }
    }

    private var disconnectedPinnedID: String? {
      guard case .pinned(let pinnedID) = settings.values.displayPolicy else { return nil }
      return host.displays.contains { $0.stableID == pinnedID } ? nil : pinnedID
    }
  }

  private struct PendingTrustApproval: Identifiable {
    let plugin: ExternalPluginSupervisor.ManagedPlugin
    let expectedSHA256: String

    var id: PluginID { plugin.id }
  }

  private struct PluginSettingsView: View {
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
              sectionHeader(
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
          externalPluginsSection(
            filtered: filteredExternal,
            isSearching: isSearching,
            hasExternalContent: hasExternalContent,
            toggleAnimation: toggleAnimation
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
        let executablePath = sanitizedDisplayPath(item.discovered.executableURL.path)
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

    private func sanitizedDisplayPath(_ path: String) -> String {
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

    private func sectionHeader(
      title: String,
      systemImage: String,
      countText: String,
      isExpanded: Bool
    ) -> some View {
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

    private func externalPluginsSection(
      filtered: [ExternalPluginSupervisor.ManagedPlugin],
      isSearching: Bool,
      hasExternalContent: Bool,
      toggleAnimation: Animation?
    ) -> some View {
      let isExpanded = expansion.isExternalSectionExpanded(
        isSearching: isSearching, hasExternalContent: hasExternalContent)
      return Section {
        Button {
          withAnimation(toggleAnimation) {
            expansion.toggleExternal(hasExternalContent: hasExternalContent)
          }
        } label: {
          sectionHeader(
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

          communityCatalogDisclosure
        }
      }
    }

    private var communityCatalogDisclosure: some View {
      DisclosureGroup(
        NotchStrings.string("Community Catalog"),
        isExpanded: $isCatalogExpanded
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

    private func openPluginsFolder() {
      guard let url = externalPlugins.pluginsDirectory else { return }
      try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
      NSWorkspace.shared.open(url)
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

    private func permissionList(_ manifest: PluginManifest) -> String {
      manifest.permissions.map(\.displayName).sorted().formatted()
    }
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
