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
        Tab("General", systemImage: "gearshape") {
          GeneralSettingsView(hub: hub)
        }
        Tab("Plugins", systemImage: "puzzlepiece.extension") {
          PluginSettingsView(plugins: hub.plugins)
        }
        if let updatesContent {
          Tab("Updates", systemImage: "arrow.triangle.2.circlepath") {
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
    private let activities: LiveActivityCoordinator

    init(hub: NotchHub) {
      _settings = Bindable(hub.settings)
      host = hub.host
      launchAtLogin = hub.launchAtLogin
      activities = hub.activities
    }

    var body: some View {
      Form {
        startupSection
        appearanceSection
        displaySection
        triggerSection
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

    private var startupSection: some View {
      Section("Startup") {
        Toggle("Launch at login", isOn: launchAtLoginBinding)
          .disabled(!launchAtLogin.isAvailable)
          .accessibilityIdentifier("settings.launchAtLogin")
        switch launchAtLogin.status {
        case .requiresApproval:
          HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
              .foregroundStyle(.orange)
              .accessibilityHidden(true)
            Text("Requires approval in System Settings › General › Login Items.")
              .font(.footnote)
              .foregroundStyle(.secondary)
            Spacer()
            Button("Open Login Items…") {
              launchAtLogin.openSystemSettings()
            }
            .accessibilityIdentifier("settings.openLoginItems")
          }
        case .notFound:
          Text("Available when running Notch Hub from an installed app bundle.")
            .font(.footnote)
            .foregroundStyle(.secondary)
        case .enabled, .notRegistered:
          EmptyView()
        }
        if let error = launchAtLogin.lastError {
          Text(error)
            .font(.footnote)
            .foregroundStyle(.red)
            .accessibilityLabel("Launch at login error: \(error)")
        }
      }
    }

    private var appearanceSection: some View {
      Section("Appearance") {
        Picker("Style", selection: $settings.values.theme) {
          Text("Liquid Glass").tag(NotchTheme.liquidGlass)
          Text("Classic Black").tag(NotchTheme.classicBlack)
        }
        .accessibilityIdentifier("settings.theme")
        Text("The compact notch stays black in both styles so the camera housing blends in.")
          .font(.footnote)
          .foregroundStyle(.secondary)
      }
    }

    private var displaySection: some View {
      Section("Display") {
        Picker("Show on", selection: $settings.values.displayPolicy) {
          Text("Active display").tag(DisplayPolicy.followActiveDisplay)
          Text("Built-in display").tag(DisplayPolicy.builtInDisplay)
          Text("Primary display").tag(DisplayPolicy.primaryDisplay)
          if !displayOptions.isEmpty || disconnectedPinnedID != nil {
            Divider()
            ForEach(displayOptions) { option in
              Text(option.label).tag(option.policy)
            }
            if let pinnedID = disconnectedPinnedID {
              Text("Disconnected display").tag(DisplayPolicy.pinned(pinnedID))
            }
          }
        }
        .accessibilityIdentifier("settings.displayPolicy")
        if disconnectedPinnedID != nil {
          Text(
            "The pinned display is disconnected. Showing on the primary display until it returns."
          )
          .font(.footnote)
          .foregroundStyle(.secondary)
        }
      }
    }

    private var triggerSection: some View {
      Section("Notch Trigger") {
        Picker("Open notch", selection: $settings.values.triggerMode) {
          Text("Hover and click").tag(NotchTriggerMode.hoverAndClick)
          Text("Click only").tag(NotchTriggerMode.clickOnly)
        }
        .accessibilityIdentifier("settings.triggerMode")
        if settings.values.triggerMode == .hoverAndClick {
          delaySlider(
            title: "Hover open delay",
            value: $settings.values.hoverOpenDelay,
            range: NotchSettings.hoverOpenDelayRange,
            step: 0.01,
            identifier: "settings.hoverOpenDelay"
          )
        }
        delaySlider(
          title: "Hover close delay",
          value: $settings.values.hoverCloseDelay,
          range: NotchSettings.hoverCloseDelayRange,
          step: 0.05,
          identifier: "settings.hoverCloseDelay"
        )
        if settings.values.triggerMode == .clickOnly {
          Text("Hovering won't open the notch. Click it or open the Command Palette to expand.")
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
      }
    }

    private var activitiesSection: some View {
      Section("Live Activities") {
        Stepper(
          "Simultaneous Live Activities: \(settings.values.visibleActivityLimit)",
          value: $settings.values.visibleActivityLimit,
          in: NotchSettings.visibleActivityLimits
        )
        .accessibilityIdentifier("settings.visibleActivityLimit")
      }
    }

    private var privacySection: some View {
      Section("Privacy") {
        Toggle(isOn: $settings.values.isHiddenFromScreenCapture) {
          Text("Hide from screen capture")
          Text(
            "Applies to the notch and file drop panels. Best effort: macOS does not guarantee "
              + "that every capture tool respects this."
          )
        }
        .accessibilityIdentifier("settings.hideFromScreenCapture")
      }
    }

    private var focusSection: some View {
      Section("Focus Filters") {
        LabeledContent(
          "Focus Filters",
          value: activities.focusPolicy.isRestricted ? "Active" : "Off"
        )
        .accessibilityIdentifier("settings.focusFilterStatus")
        Text(
          "Configure per-Focus plugin visibility and activity filtering in System Settings › Focus."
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
            .accessibilityValue("\(milliseconds) milliseconds")
            .accessibilityIdentifier(identifier)
          Text("\(milliseconds) ms")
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
        let base = display.name.isEmpty ? "Display \(display.id)" : display.name
        counts[base, default: 0] += 1
      }
      var seen: [String: Int] = [:]
      return host.displays.map { display in
        let base = display.name.isEmpty ? "Display \(display.id)" : display.name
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

  private struct PluginSettingsView: View {
    let plugins: PluginRegistry

    @State private var filter = ""

    var body: some View {
      Form {
        TextField("Search", text: $filter, prompt: Text("Plugin name or description"))
        ForEach(PluginCategory.allCases, id: \.self) { category in
          let entries = entries(in: category)
          if !entries.isEmpty {
            Section(category.displayName) {
              ForEach(entries) { row(for: $0) }
            }
          }
        }
      }
      .formStyle(.grouped)
    }

    private func entries(in category: PluginCategory) -> [PluginRegistry.Entry] {
      plugins.entries.filter { entry in
        let manifest = entry.manifest
        guard manifest.category == category else { return false }
        return filter.isEmpty
          || manifest.name.localizedStandardContains(filter)
          || manifest.summary.localizedStandardContains(filter)
      }
    }

    @ViewBuilder private func row(for entry: PluginRegistry.Entry) -> some View {
      Toggle(isOn: isEnabled(entry.id)) {
        Label(entry.manifest.name, systemImage: entry.manifest.systemImage)
        Text(entry.manifest.summary)
      }
      if !entry.manifest.permissions.isEmpty {
        LabeledContent("May ask for", value: permissionList(entry.manifest))
      }
      if case .failed(let reason) = entry.state {
        LabeledContent("Could not start: \(reason)") {
          Button("Try Again") { plugins.setEnabled(true, for: entry.id) }
        }
      }
      if let settings = plugins.activePlugin(entry.id)?.makeSettingsView() {
        settings
      }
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
      case .communication: "Communication"
      case .developer: "Developer"
      case .media: "Media"
      case .productivity: "Productivity"
      case .system: "System"
      }
    }
  }

  extension PluginPermission {
    fileprivate var displayName: String {
      switch self {
      case .accessibility: "Accessibility"
      case .audioCapture: "System Audio Recording"
      case .automation: "Automation"
      case .bluetooth: "Bluetooth"
      case .calendars: "Calendars"
      case .camera: "Camera"
      case .downloadsFolder: "Downloads Folder"
      case .keychain: "Keychain"
      case .localNetwork: "Local Network"
      case .location: "Location"
      case .microphone: "Microphone"
      case .notifications: "Notifications"
      case .reminders: "Reminders"
      case .screenRecording: "Screen Recording"
      case .speechRecognition: "Speech Recognition"
      }
    }
  }
#endif
