#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  /// The first-run window: what the notch is, which plugins to switch on, Skip and Done. A thin
  /// view over `OnboardingController`; it never asks the system for anything.
  struct OnboardingView: View {
    let controller: OnboardingController
    let close: () -> Void

    var body: some View {
      VStack(spacing: 0) {
        header
        Divider()
        presetPicker
        pluginList
        Divider()
        footer
      }
      .frame(width: 620, height: 640)
    }

    private var header: some View {
      HStack(alignment: .top, spacing: 14) {
        Image(systemName: "rectangle.topthird.inset.filled")
          .font(.system(size: 34))
          .foregroundStyle(.tint)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 6) {
          Text(NotchStrings.string("Welcome to Notch Hub"))
            .font(.title2.bold())
            .accessibilityAddTraits(.isHeader)
          Text(
            NotchStrings.string(
              "Notch Hub turns the notch of your Mac into a small hub. Hover over it or click it "
                + "to open it. Each plugin is a tab, and some show a short Live Activity in the "
                + "compact notch.")
          )
          Text(
            NotchStrings.string(
              "Choose the plugins you want. You can change this at any time in "
                + "Settings › Plugins.")
          )
          Label(
            NotchStrings.string(
              "Nothing is requested now. A permission is only asked for when you use a feature "
                + "that needs it."),
            systemImage: "lock.shield"
          )
          .font(.callout)
          .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
      }
      .padding(20)
    }

    private var presetPicker: some View {
      VStack(alignment: .leading, spacing: 6) {
        Picker(NotchStrings.string("Preset"), selection: presetBinding) {
          ForEach(OnboardingPreset.allCases) { preset in
            Text(preset.title).tag(Optional(preset))
          }
          if controller.activePreset == nil {
            Text(NotchStrings.string("Custom")).tag(OnboardingPreset?.none)
          }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("onboarding.preset")
        Text(controller.activePreset?.summary ?? "")
          .font(.footnote)
          .foregroundStyle(.secondary)
          .frame(minHeight: 30, alignment: .topLeading)
      }
      .padding(.horizontal, 20)
      .padding(.vertical, 12)
    }

    private var presetBinding: Binding<OnboardingPreset?> {
      Binding(
        get: { controller.activePreset },
        set: { preset in
          if let preset { controller.choose(preset) }
        }
      )
    }

    private var pluginList: some View {
      Form {
        ForEach(controller.catalog.sections) { section in
          Section(section.group.title) {
            ForEach(section.rows) { row in
              pluginRow(row)
            }
          }
        }
      }
      .formStyle(.grouped)
    }

    private func pluginRow(_ row: OnboardingPluginRow) -> some View {
      Toggle(
        isOn: Binding(
          get: { controller.selection.isEnabled(row.id) },
          set: { controller.setEnabled($0, for: row.id) }
        )
      ) {
        Label(row.manifest.name, systemImage: row.manifest.systemImage)
        Text(row.manifest.summary)
        Text(permissionLine(row))
          .foregroundStyle(.secondary)
      }
      .accessibilityIdentifier("onboarding.plugin.\(row.id.rawValue)")
    }

    private func permissionLine(_ row: OnboardingPluginRow) -> String {
      guard !row.permissions.isEmpty else {
        return NotchStrings.string("Never asks for permissions")
      }
      let names = row.permissions.map(\.displayName).sorted {
        $0.localizedStandardCompare($1) == .orderedAscending
      }.formatted()
      return NotchStrings.format("May ask for later: %@", names)
    }

    private var footer: some View {
      HStack {
        Button(NotchStrings.string("Skip")) {
          controller.skip()
          close()
        }
        .help(NotchStrings.string("Skip keeps the default plugins."))
        .accessibilityIdentifier("onboarding.skip")
        Spacer()
        Button(NotchStrings.string("Done")) {
          controller.finish()
          close()
        }
        .keyboardShortcut(.defaultAction)
        .accessibilityIdentifier("onboarding.done")
      }
      .padding(16)
    }
  }
#endif
