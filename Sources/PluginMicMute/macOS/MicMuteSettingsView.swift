#if os(macOS)
  import AppKit
  import NotchPluginSDK
  import Observation
  import SwiftUI

  /// Settings › Plugins › Microphone Mute: optional Carbon global shortcut recorder.
  ///
  /// Uses a local `.keyDown` event monitor strictly while recording and suspends the active global
  /// shortcut so pressing it captures the combo instead of toggling mute.
  struct MicMuteSettingsView: View {
    @State private var recorder: GlobalShortcutRecorderModel

    init(model: MicMuteModel) {
      _recorder = State(initialValue: GlobalShortcutRecorderModel(model: model))
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        LabeledContent(L10n.string("Global shortcut")) {
          HStack(spacing: 8) {
            shortcutBadge
            Button(
              recorder.isRecording
                ? L10n.string("Press shortcut…") : L10n.string("Record Shortcut…")
            ) {
              if recorder.isRecording {
                recorder.stopRecording()
              } else {
                recorder.startRecording()
              }
            }
            .disabled(!recorder.model.isHotkeyAvailable)
            .accessibilityLabel(
              recorder.isRecording
                ? L10n.string("Cancel recording shortcut")
                : L10n.string("Record Microphone Mute shortcut")
            )
            .accessibilityIdentifier("settings.micMuteShortcut.record")

            if recorder.model.shortcut != .recommended {
              Button(L10n.format("Default (%@)", GlobalShortcut.recommended.displayString)) {
                recorder.applyShortcut(.recommended)
              }
              .disabled(!recorder.model.isHotkeyAvailable)
              .accessibilityLabel(
                L10n.format(
                  "Use default shortcut %@", GlobalShortcut.recommended.accessibilityDescription)
              )
              .accessibilityIdentifier("settings.micMuteShortcut.default")
            }

            if recorder.model.shortcut != nil {
              Button(L10n.string("Clear")) {
                recorder.applyShortcut(nil)
              }
              .accessibilityLabel(L10n.string("Clear Microphone Mute shortcut"))
              .accessibilityIdentifier("settings.micMuteShortcut.clear")
            }
          }
        }

        if let validationMessage = recorder.validationMessage {
          Label(validationMessage, systemImage: "exclamationmark.circle.fill")
            .font(.footnote)
            .foregroundStyle(.orange)
        }

        statusFootnote
      }
      .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) {
        _ in
        recorder.stopRecording()
      }
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
      ) { _ in
        recorder.stopRecording()
      }
      .onDisappear {
        recorder.stopRecording()
      }
    }

    private var shortcutBadge: some View {
      let current = recorder.model.shortcut
      return Text(
        recorder.isRecording
          ? L10n.string("Waiting…") : (current?.displayString ?? L10n.string("Not Set"))
      )
      .font(.callout.monospaced())
      .foregroundStyle(recorder.isRecording || current == nil ? .secondary : .primary)
      .padding(.horizontal, 8)
      .padding(.vertical, 3)
      .background(
        RoundedRectangle(cornerRadius: 6, style: .continuous)
          .fill(Color.primary.opacity(recorder.isRecording ? 0.12 : 0.06))
      )
      .overlay(
        RoundedRectangle(cornerRadius: 6, style: .continuous)
          .strokeBorder(
            recorder.isRecording ? Color.accentColor : Color.primary.opacity(0.15),
            lineWidth: recorder.isRecording ? 1.5 : 1
          )
      )
      .accessibilityLabel(
        recorder.isRecording
          ? L10n.string("Recording new shortcut")
          : (current.map { L10n.format("Current shortcut: %@", $0.accessibilityDescription) }
            ?? L10n.string("No shortcut set"))
      )
    }

    @ViewBuilder
    private var statusFootnote: some View {
      if recorder.isRecording {
        Text(
          L10n.string(
            "Press a shortcut with Command, Option, or Control. Press Esc to cancel, or Delete to clear."
          )
        )
        .font(.footnote)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("settings.micMuteShortcut.status")
      } else {
        switch recorder.model.status {
        case .registered(let shortcut):
          Text(
            L10n.format(
              "Press %@ anywhere to toggle microphone mute. No Accessibility permission required.",
              shortcut.displayString
            )
          )
          .font(.footnote)
          .foregroundStyle(.secondary)
          .accessibilityIdentifier("settings.micMuteShortcut.status")
        case .conflict(let shortcut, let osStatus):
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
              .foregroundStyle(.orange)
              .accessibilityHidden(true)
            Text(
              L10n.format(
                "Could not register %@ (error %lld). It may already be in use by another app or macOS.",
                shortcut.displayString,
                Int(osStatus)
              )
            )
            .font(.footnote)
            .foregroundStyle(.orange)
          }
          .accessibilityIdentifier("settings.micMuteShortcut.status")
        case .suspended:
          Text(
            L10n.string(
              "Press a shortcut with Command, Option, or Control. Press Esc to cancel, or Delete to clear."
            )
          )
          .font(.footnote)
          .foregroundStyle(.secondary)
          .accessibilityIdentifier("settings.micMuteShortcut.status")
        case .disabled:
          Text(
            L10n.string(
              "Optional. Off by default. Assign a shortcut to mute or unmute your microphone from any app without Accessibility permission."
            )
          )
          .font(.footnote)
          .foregroundStyle(.secondary)
          .accessibilityIdentifier("settings.micMuteShortcut.status")
        case .unavailable:
          Text(L10n.string("Global shortcuts are unavailable in this environment."))
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("settings.micMuteShortcut.status")
        }
      }
    }
  }

  /// Owns recording state and the local `NSEvent` monitor without retaining the SwiftUI view.
  @Observable
  @MainActor
  private final class GlobalShortcutRecorderModel {
    let model: MicMuteModel
    private(set) var isRecording = false
    private(set) var validationMessage: String?
    @ObservationIgnored private var token: Any?

    init(model: MicMuteModel) {
      self.model = model
    }

    isolated deinit {
      removeMonitor()
      if isRecording {
        isRecording = false
        model.setRecording(false)
      }
    }

    func startRecording() {
      guard !isRecording, model.isHotkeyAvailable else { return }
      validationMessage = nil
      isRecording = true
      model.setRecording(true)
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
      model.setRecording(false)
    }

    func applyShortcut(_ shortcut: GlobalShortcut?) {
      validationMessage = nil
      model.setShortcut(shortcut)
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
          validationMessage = L10n.string("Include Command, Option, or Control with the key.")
        case .unsupportedKeyCode:
          validationMessage = L10n.string("That key can't be used as a global shortcut.")
        case .reservedSystemShortcut:
          validationMessage = L10n.format(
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
