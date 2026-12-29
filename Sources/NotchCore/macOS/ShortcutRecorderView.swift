#if os(macOS)
  import AppKit
  import Observation
  import SwiftUI
  import NotchPluginSDK

  /// Compact recorder control for the Command Palette global shortcut in Settings.
  ///
  /// Uses a local `.keyDown` event monitor strictly while recording and suspends the active global
  /// shortcut so pressing it captures the combo instead of toggling the palette.
  struct ShortcutRecorderView: View {
    @State private var model: ShortcutRecorderModel

    init(globalShortcut: GlobalShortcutController) {
      _model = State(initialValue: ShortcutRecorderModel(globalShortcut: globalShortcut))
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        LabeledContent(NotchStrings.string("Global shortcut")) {
          HStack(spacing: 8) {
            shortcutBadge
            Button(
              model.isRecording
                ? NotchStrings.string("Press shortcut…") : NotchStrings.string("Record Shortcut…")
            ) {
              if model.isRecording {
                model.stopRecording()
              } else {
                model.startRecording()
              }
            }
            .disabled(!model.globalShortcut.isAvailable)
            .accessibilityLabel(
              model.isRecording
                ? NotchStrings.string("Cancel recording shortcut")
                : NotchStrings.string("Record Command Palette shortcut")
            )
            .accessibilityIdentifier("settings.commandPaletteShortcut.record")

            if model.globalShortcut.shortcut != .recommendedCommandPalette {
              Button(
                NotchStrings.format(
                  "Default (%@)", GlobalShortcut.recommendedCommandPalette.displayString)
              ) {
                model.applyShortcut(.recommendedCommandPalette)
              }
              .disabled(!model.globalShortcut.isAvailable)
              .accessibilityLabel(
                NotchStrings.format(
                  "Use default shortcut %@",
                  GlobalShortcut.recommendedCommandPalette.accessibilityDescription)
              )
              .accessibilityIdentifier("settings.commandPaletteShortcut.default")
            }

            if model.globalShortcut.shortcut != nil {
              Button(NotchStrings.string("Clear")) {
                model.applyShortcut(nil)
              }
              .accessibilityLabel(NotchStrings.string("Clear Command Palette shortcut"))
              .accessibilityIdentifier("settings.commandPaletteShortcut.clear")
            }
          }
        }

        if let validationMessage = model.validationMessage {
          Label(validationMessage, systemImage: "exclamationmark.circle.fill")
            .font(.footnote)
            .foregroundStyle(.orange)
        }

        statusFootnote
      }
      .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) {
        _ in
        model.stopRecording()
      }
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
      ) { _ in
        model.stopRecording()
      }
      .onDisappear {
        model.stopRecording()
      }
    }

    private var shortcutBadge: some View {
      let current = model.globalShortcut.shortcut
      return Text(
        model.isRecording
          ? NotchStrings.string("Waiting…")
          : (current?.displayString ?? NotchStrings.string("Not Set"))
      )
      .font(.callout.monospaced())
      .foregroundStyle(model.isRecording || current == nil ? .secondary : .primary)
      .padding(.horizontal, 8)
      .padding(.vertical, 3)
      .background(
        RoundedRectangle(cornerRadius: 6, style: .continuous)
          .fill(Color.primary.opacity(model.isRecording ? 0.12 : 0.06))
      )
      .overlay(
        RoundedRectangle(cornerRadius: 6, style: .continuous)
          .strokeBorder(
            model.isRecording ? Color.accentColor : Color.primary.opacity(0.15),
            lineWidth: model.isRecording ? 1.5 : 1
          )
      )
      .accessibilityLabel(
        model.isRecording
          ? NotchStrings.string("Recording new shortcut")
          : (current.map {
            NotchStrings.format("Current shortcut: %@", $0.accessibilityDescription)
          }
            ?? NotchStrings.string("No shortcut set"))
      )
    }

    @ViewBuilder
    private var statusFootnote: some View {
      if model.isRecording {
        Text(
          NotchStrings.string(
            "Press a shortcut with Command, Option, or Control. "
              + "Press Esc to cancel, or Delete to clear.")
        )
        .font(.footnote)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("settings.commandPaletteShortcut.status")
      } else {
        switch model.globalShortcut.status {
        case .registered(let shortcut):
          Text(
            NotchStrings.format(
              "Press %@ anywhere to toggle the Command Palette. "
                + "No Accessibility permission required.", shortcut.displayString)
          )
          .font(.footnote)
          .foregroundStyle(.secondary)
          .accessibilityIdentifier("settings.commandPaletteShortcut.status")
        case .conflict(let shortcut, let osStatus):
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
              .foregroundStyle(.orange)
              .accessibilityHidden(true)
            Text(
              NotchStrings.format(
                "Could not register %@ (error %d). "
                  + "It may already be in use by another app or macOS.",
                shortcut.displayString, osStatus)
            )
            .font(.footnote)
            .foregroundStyle(.orange)
          }
          .accessibilityIdentifier("settings.commandPaletteShortcut.status")
        case .suspended:
          Text(
            NotchStrings.string(
              "Press a shortcut with Command, Option, or Control. "
                + "Press Esc to cancel, or Delete to clear.")
          )
          .font(.footnote)
          .foregroundStyle(.secondary)
          .accessibilityIdentifier("settings.commandPaletteShortcut.status")
        case .disabled:
          Text(
            NotchStrings.string(
              "Optional. Assign a shortcut to toggle the Command Palette from any app "
                + "without Accessibility permission.")
          )
          .font(.footnote)
          .foregroundStyle(.secondary)
          .accessibilityIdentifier("settings.commandPaletteShortcut.status")
        case .unavailable:
          Text(NotchStrings.string("Global shortcuts are unavailable in this environment."))
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("settings.commandPaletteShortcut.status")
        }
      }
    }
  }

  /// Owns recording state and the local `NSEvent` monitor without retaining the SwiftUI view.
  @Observable
  @MainActor
  private final class ShortcutRecorderModel {
    let globalShortcut: GlobalShortcutController
    private(set) var isRecording = false
    private(set) var validationMessage: String?
    @ObservationIgnored private var token: Any?

    init(globalShortcut: GlobalShortcutController) {
      self.globalShortcut = globalShortcut
    }

    isolated deinit {
      removeMonitor()
      if isRecording {
        isRecording = false
        globalShortcut.setRecording(false)
      }
    }

    func startRecording() {
      guard !isRecording, globalShortcut.isAvailable else { return }
      validationMessage = nil
      isRecording = true
      globalShortcut.setRecording(true)
      removeMonitor()
      token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        guard let self else { return event }
        return self.handleKeyDown(event)
      }
    }

    func stopRecording() {
      removeMonitor()
      guard isRecording else { return }
      isRecording = false
      validationMessage = nil
      globalShortcut.setRecording(false)
    }

    func applyShortcut(_ shortcut: GlobalShortcut?) {
      validationMessage = nil
      globalShortcut.setShortcut(shortcut)
      stopRecording()
    }

    private func removeMonitor() {
      guard let token else { return }
      NSEvent.removeMonitor(token)
      self.token = nil
    }

    private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
      guard isRecording else { return event }
      if event.isARepeat { return nil }

      let keyCode = UInt32(event.keyCode)
      let modifiers = Self.shortcutModifiers(from: event.modifierFlags)

      if keyCode == GlobalShortcutKey.escape && modifiers.isEmpty {
        stopRecording()
        return nil
      }

      if (keyCode == GlobalShortcutKey.delete || keyCode == GlobalShortcutKey.forwardDelete)
        && modifiers.isEmpty
      {
        applyShortcut(nil)
        return nil
      }

      let candidate = GlobalShortcut(keyCode: keyCode, modifiers: modifiers)
      if let error = candidate.validationError {
        switch error {
        case .missingPrimaryModifier:
          validationMessage = NotchStrings.string(
            "Include Command, Option, or Control with the key.")
        case .unsupportedKeyCode:
          validationMessage = NotchStrings.string("That key can't be used as a global shortcut.")
        case .reservedSystemShortcut:
          validationMessage = NotchStrings.format(
            "%@ is reserved by macOS. Choose another shortcut.", candidate.displayString)
        }
        return nil
      }

      applyShortcut(candidate)
      return nil
    }

    private static func shortcutModifiers(
      from flags: NSEvent.ModifierFlags
    ) -> GlobalShortcut.Modifiers {
      let normalized = flags.intersection(.deviceIndependentFlagsMask)
      var result: GlobalShortcut.Modifiers = []
      if normalized.contains(.command) { result.insert(.command) }
      if normalized.contains(.option) { result.insert(.option) }
      if normalized.contains(.control) { result.insert(.control) }
      if normalized.contains(.shift) { result.insert(.shift) }
      return result
    }
  }
#endif
