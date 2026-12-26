#if os(macOS)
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
          GeneralSettingsView(settings: hub.settings)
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
      .frame(width: 520, height: 420)
    }
  }

  private struct GeneralSettingsView: View {
    @Bindable var settings: NotchSettings

    var body: some View {
      Form {
        Picker("Appearance", selection: $settings.values.theme) {
          Text("Liquid Glass").tag(NotchTheme.liquidGlass)
          Text("Classic Black").tag(NotchTheme.classicBlack)
        }
        Picker("Show on", selection: $settings.values.displayPolicy) {
          Text("Active display").tag(DisplayPolicy.followActiveDisplay)
          Text("Built-in display").tag(DisplayPolicy.builtInDisplay)
          Text("Primary display").tag(DisplayPolicy.primaryDisplay)
        }
        Stepper(
          "Simultaneous Live Activities: \(settings.values.visibleActivityLimit)",
          value: $settings.values.visibleActivityLimit,
          in: NotchSettings.visibleActivityLimits
        )
        Toggle(isOn: $settings.values.isHiddenFromScreenCapture) {
          Text("Hide from screen capture")
          Text("Best effort. macOS does not guarantee that every capture tool respects this.")
        }
      }
      .formStyle(.grouped)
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
      case .calendars: "Calendars"
      case .camera: "Camera"
      case .keychain: "Keychain"
      case .microphone: "Microphone"
      case .notifications: "Notifications"
      case .reminders: "Reminders"
      case .speechRecognition: "Speech Recognition"
      }
    }
  }
#endif
