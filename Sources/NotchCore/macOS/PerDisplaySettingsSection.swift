#if os(macOS)
  import SwiftUI

  /// Settings › General section that customizes one display, or keeps every display on the
  /// global settings. Edits are stored through `NotchSettings.setConfiguration(_:forDisplay:)`.
  struct PerDisplaySettingsSection: View {
    let settings: NotchSettings
    let host: NotchHostModel
    let hub: NotchRig

    @State private var selectedDisplayID: String?

    var body: some View {
      Section(NotchStrings.string("Per-Display Settings")) {
        Picker(NotchStrings.string("Configure"), selection: $selectedDisplayID) {
          Text(NotchStrings.string("All displays (default)")).tag(String?.none)
          ForEach(choices) { choice in
            Text(choice.label).tag(choice.id as String?)
          }
        }
        .accessibilityIdentifier("settings.display.configure")

        if let displayID = selectedDisplayID {
          controls(for: displayID)
          Text(
            NotchStrings.string(
              "A display without its own settings uses the global ones. Settings are remembered "
                + "when a display is unplugged.")
          )
          .font(.footnote)
          .foregroundStyle(.secondary)
        } else {
          Text(
            NotchStrings.string(
              "Each display uses these global settings unless you customize it below.")
          )
          .font(.footnote)
          .foregroundStyle(.secondary)
        }
      }
      .onChange(of: host.displays.map(\.stableID), initial: true) { _, _ in
        reconcileSelection()
      }
      .onChange(of: Set(settings.values.displayConfigurations.keys), initial: true) { _, _ in
        reconcileSelection()
      }
    }

    @ViewBuilder
    private func controls(for displayID: String) -> some View {
      Toggle(
        NotchStrings.string("Show notch on this display"),
        isOn: configurationBinding(
          for: displayID,
          read: { $0.isNotchShown ?? true },
          write: { $0.isNotchShown = $1 ? nil : false }
        )
      )
      .accessibilityIdentifier("settings.display.isNotchShown")

      Picker(
        NotchStrings.string("Style"),
        selection: configurationBinding(
          for: displayID,
          read: { $0.theme },
          write: { $0.theme = $1 }
        )
      ) {
        Text(NotchStrings.string("Same as all displays")).tag(NotchTheme?.none)
        Text(NotchStrings.string("Liquid Glass")).tag(NotchTheme.liquidGlass as NotchTheme?)
        Text(NotchStrings.string("Classic Black")).tag(NotchTheme.classicBlack as NotchTheme?)
      }
      .accessibilityIdentifier("settings.display.theme")

      Picker(
        NotchStrings.string("Open notch"),
        selection: configurationBinding(
          for: displayID,
          read: { $0.triggerMode },
          write: { $0.triggerMode = $1 }
        )
      ) {
        Text(NotchStrings.string("Same as all displays")).tag(NotchTriggerMode?.none)
        Text(NotchStrings.string("Hover and click")).tag(
          NotchTriggerMode.hoverAndClick as NotchTriggerMode?)
        Text(NotchStrings.string("Click only")).tag(NotchTriggerMode.clickOnly as NotchTriggerMode?)
      }
      .accessibilityIdentifier("settings.display.triggerMode")

      DisclosureGroup(NotchStrings.string("Plugins on this display")) {
        ForEach(hub.assignablePluginEntries) { entry in
          Toggle(
            entry.manifest.name,
            isOn: configurationBinding(
              for: displayID,
              read: { !$0.hiddenPlugins.contains(entry.id.rawValue) },
              write: { configuration, shown in
                if shown {
                  configuration.hiddenPlugins.remove(entry.id.rawValue)
                } else {
                  configuration.hiddenPlugins.insert(entry.id.rawValue)
                }
              }
            )
          )
          .accessibilityIdentifier("settings.display.plugin.\(entry.id.rawValue)")
        }
      }
      .accessibilityIdentifier("settings.display.plugins")

      Button(NotchStrings.string("Reset this display"), role: .destructive) {
        settings.resetConfiguration(forDisplay: displayID)
      }
      .accessibilityIdentifier("settings.display.reset")
    }

    /// A binding to one field of a display's configuration. Reads fall back to the global value
    /// through `read`; every write goes through `edit`.
    private func configurationBinding<Value>(
      for displayID: String,
      read: @escaping (DisplayConfiguration) -> Value,
      write: @escaping (inout DisplayConfiguration, Value) -> Void
    ) -> Binding<Value> {
      Binding {
        read(settings.configuration(forDisplay: displayID))
      } set: { newValue in
        edit(displayID) { write(&$0, newValue) }
      }
    }

    /// The single write path: reads the stored configuration, applies `mutate`, records the
    /// display's current name while it is connected, and stores the result.
    private func edit(_ displayID: String, _ mutate: (inout DisplayConfiguration) -> Void) {
      var configuration = settings.configuration(forDisplay: displayID)
      mutate(&configuration)
      if let display = connectedDisplay(displayID), !display.name.isEmpty {
        configuration.lastKnownName = display.name
      }
      settings.setConfiguration(configuration, forDisplay: displayID)
    }

    /// Clears the selection when the selected display is neither connected nor has a stored
    /// configuration, so the picker never shows a blank entry.
    private func reconcileSelection() {
      guard let displayID = selectedDisplayID else { return }
      if !isConnected(displayID) && settings.values.displayConfigurations[displayID] == nil {
        selectedDisplayID = nil
      }
    }

    private func connectedDisplay(_ displayID: String) -> DisplayMetrics? {
      host.displays.first { $0.stableID == displayID }
    }

    private func isConnected(_ displayID: String) -> Bool {
      connectedDisplay(displayID) != nil
    }

    /// Connected displays first, labelled like the "Show on" picker, then displays that have a
    /// stored configuration but are not connected.
    private var choices: [DisplayChoice] {
      connectedChoices + disconnectedChoices
    }

    private var connectedChoices: [DisplayChoice] {
      func baseName(_ display: DisplayMetrics) -> String {
        display.name.isEmpty
          ? NotchStrings.format("Display %@", String(display.id)) : display.name
      }

      // Twins (same base name) are numbered by stableID, not by array order, so a label does
      // not move when the system reorders displays.
      let twinsByName = Dictionary(grouping: host.displays, by: baseName)
      var numbers: [String: Int] = [:]
      for twins in twinsByName.values where twins.count > 1 {
        for (offset, twin) in twins.sorted(by: { $0.stableID < $1.stableID }).enumerated() {
          numbers[twin.stableID] = offset + 1
        }
      }
      return host.displays.map { display in
        let base = baseName(display)
        let label = numbers[display.stableID].map { "\(base) (\($0))" } ?? base
        return DisplayChoice(id: display.stableID, label: label)
      }
    }

    private var disconnectedChoices: [DisplayChoice] {
      settings.values.displayConfigurations
        .filter { !isConnected($0.key) }
        .map { displayID, configuration in
          DisplayChoice(
            id: displayID,
            label: NotchStrings.format(
              "%@ (disconnected)",
              configuration.lastKnownName ?? NotchStrings.string("Disconnected display"))
          )
        }
        .sorted { ($0.label, $0.id) < ($1.label, $1.id) }
    }
  }

  private struct DisplayChoice: Identifiable {
    let id: String
    let label: String
  }
#endif
