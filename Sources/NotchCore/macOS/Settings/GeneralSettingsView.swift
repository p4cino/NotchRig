#if os(macOS)
  import AppKit
  import NotchPluginSDK
  import SwiftUI

  private struct DisplayOption: Identifiable {
    let policy: DisplayPolicy
    let label: String

    var id: DisplayPolicy { policy }
  }

  struct GeneralSettingsView: View {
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
            .accessibilityValue(NotchStrings.format("%lld%%", percent))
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
#endif
