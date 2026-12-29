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
        LabeledContent("Global shortcut") {
          HStack(spacing: 8) {
            shortcutBadge
            Button(recorder.isRecording ? "Press shortcut…" : "Record Shortcut…") {
              if recorder.isRecording {
                recorder.stopRecording()
              } else {
                recorder.startRecording()
              }
            }
            .disabled(!recorder.model.isHotkeyAvailable)
            .accessibilityLabel(
              recorder.isRecording
                ? "Cancel recording shortcut" : "Record Microphone Mute shortcut"
            )
            .accessibilityIdentifier("settings.micMuteShortcut.record")

            if recorder.model.shortcut != .recommended {
              Button("Default (\(GlobalShortcut.recommended.displayString))") {
                recorder.applyShortcut(.recommended)
              }
              .disabled(!recorder.model.isHotkeyAvailable)
              .accessibilityLabel(
                "Use default shortcut \(GlobalShortcut.recommended.accessibilityDescription)"
              )
              .accessibilityIdentifier("settings.micMuteShortcut.default")
            }

            if recorder.model.shortcut != nil {
              Button("Clear") {
                recorder.applyShortcut(nil)
              }
              .accessibilityLabel("Clear Microphone Mute shortcut")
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
      return Text(recorder.isRecording ? "Waiting…" : (current?.displayString ?? "Not Set"))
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
            ? "Recording new shortcut"
            : (current.map { "Current shortcut: \($0.accessibilityDescription)" }
              ?? "No shortcut set")
        )
    }

    @ViewBuilder
    private var statusFootnote: some View {
      if recorder.isRecording {
        Text(
          "Press a shortcut with Command, Option, or Control. "
            + "Press Esc to cancel, or Delete to clear."
        )
        .font(.footnote)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("settings.micMuteShortcut.status")
      } else {
        switch recorder.model.status {
        case .registered(let shortcut):
          Text(
            "Press \(shortcut.displayString) anywhere to toggle microphone mute. "
              + "No Accessibility permission required."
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
              "Could not register \(shortcut.displayString) (error \(osStatus)). "
                + "It may already be in use by another app or macOS."
            )
            .font(.footnote)
            .foregroundStyle(.orange)
          }
          .accessibilityIdentifier("settings.micMuteShortcut.status")
        case .suspended:
          Text(
            "Press a shortcut with Command, Option, or Control. "
              + "Press Esc to cancel, or Delete to clear."
          )
          .font(.footnote)
          .foregroundStyle(.secondary)
          .accessibilityIdentifier("settings.micMuteShortcut.status")
        case .disabled:
          Text(
            "Optional. Off by default. Assign a shortcut to mute or unmute your microphone "
              + "from any app without Accessibility permission."
          )
          .font(.footnote)
          .foregroundStyle(.secondary)
          .accessibilityIdentifier("settings.micMuteShortcut.status")
        case .unavailable:
          Text("Global shortcuts are unavailable in this environment.")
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
          validationMessage = "Include Command, Option, or Control with the key."
        case .unsupportedKeyCode:
          validationMessage = "That key can't be used as a global shortcut."
        case .reservedSystemShortcut:
          validationMessage =
            "\(candidate.displayString) is reserved by macOS. Choose another shortcut."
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
