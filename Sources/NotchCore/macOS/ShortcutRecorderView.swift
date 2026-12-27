#if os(macOS)
  import AppKit
  import SwiftUI

  /// Compact recorder control for the Command Palette global shortcut in Settings.
  ///
  /// Uses a local `.keyDown` event monitor strictly while recording and suspends the active global
  /// shortcut so pressing it captures the combo instead of toggling the palette.
  struct ShortcutRecorderView: View {
    let globalShortcut: GlobalShortcutController

    @State private var isRecording = false
    @State private var validationMessage: String?
    @State private var keyMonitor = LocalKeyMonitor()

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        LabeledContent("Global shortcut") {
          HStack(spacing: 8) {
            shortcutBadge
            Button(isRecording ? "Press shortcut…" : "Record Shortcut…") {
              if isRecording {
                stopRecording()
              } else {
                startRecording()
              }
            }
            .disabled(!globalShortcut.isAvailable)
            .accessibilityLabel(
              isRecording ? "Cancel recording shortcut" : "Record Command Palette shortcut"
            )
            .accessibilityIdentifier("settings.commandPaletteShortcut.record")

            if globalShortcut.shortcut != .recommendedCommandPalette {
              Button("Default (\(GlobalShortcut.recommendedCommandPalette.displayString))") {
                applyShortcut(.recommendedCommandPalette)
              }
              .disabled(!globalShortcut.isAvailable)
              .accessibilityLabel(
                "Use default shortcut \(GlobalShortcut.recommendedCommandPalette.accessibilityDescription)"
              )
              .accessibilityIdentifier("settings.commandPaletteShortcut.default")
            }

            if globalShortcut.shortcut != nil {
              Button("Clear") {
                applyShortcut(nil)
              }
              .accessibilityLabel("Clear Command Palette shortcut")
              .accessibilityIdentifier("settings.commandPaletteShortcut.clear")
            }
          }
        }

        if let validationMessage {
          Label(validationMessage, systemImage: "exclamationmark.circle.fill")
            .font(.footnote)
            .foregroundStyle(.orange)
        }

        statusFootnote
      }
      .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) {
        _ in
        stopRecording()
      }
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
      ) { _ in
        stopRecording()
      }
      .onDisappear {
        stopRecording()
      }
    }

    private var shortcutBadge: some View {
      let current = globalShortcut.shortcut
      return Text(isRecording ? "Waiting…" : (current?.displayString ?? "Not Set"))
        .font(.callout.monospaced())
        .foregroundStyle(isRecording || current == nil ? .secondary : .primary)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
          RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color.primary.opacity(isRecording ? 0.12 : 0.06))
        )
        .overlay(
          RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(
              isRecording ? Color.accentColor : Color.primary.opacity(0.15),
              lineWidth: isRecording ? 1.5 : 1
            )
        )
        .accessibilityLabel(
          isRecording
            ? "Recording new shortcut"
            : (current.map { "Current shortcut: \($0.accessibilityDescription)" }
              ?? "No shortcut set")
        )
    }

    @ViewBuilder
    private var statusFootnote: some View {
      switch globalShortcut.status {
      case .registered(let shortcut):
        Text(
          "Press \(shortcut.displayString) anywhere to toggle the Command Palette. "
            + "No Accessibility permission required."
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
            "Could not register \(shortcut.displayString) (error \(osStatus)). "
              + "It may already be in use by another app or macOS."
          )
          .font(.footnote)
          .foregroundStyle(.orange)
        }
        .accessibilityIdentifier("settings.commandPaletteShortcut.status")
      case .suspended:
        Text("Shortcut paused while recording. Press Esc to cancel or Delete to clear.")
          .font(.footnote)
          .foregroundStyle(.secondary)
          .accessibilityIdentifier("settings.commandPaletteShortcut.status")
      case .disabled:
        Text(
          "Optional. Assign a shortcut to toggle the Command Palette from any app "
            + "without Accessibility permission."
        )
        .font(.footnote)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("settings.commandPaletteShortcut.status")
      case .unavailable:
        Text("Global shortcuts are unavailable in this environment.")
          .font(.footnote)
          .foregroundStyle(.secondary)
          .accessibilityIdentifier("settings.commandPaletteShortcut.status")
      }
    }

    private func startRecording() {
      guard !isRecording, globalShortcut.isAvailable else { return }
      validationMessage = nil
      isRecording = true
      globalShortcut.setRecording(true)
      keyMonitor.install { event in
        handleKeyDown(event)
      }
    }

    private func stopRecording() {
      keyMonitor.remove()
      guard isRecording else { return }
      isRecording = false
      validationMessage = nil
      globalShortcut.setRecording(false)
    }

    private func applyShortcut(_ shortcut: GlobalShortcut?) {
      validationMessage = nil
      globalShortcut.setShortcut(shortcut)
      stopRecording()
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

  /// Ensures a local `NSEvent` monitor is always removed on cancel or view teardown.
  @MainActor
  private final class LocalKeyMonitor {
    private var token: Any?

    func install(_ handler: @escaping @MainActor (NSEvent) -> NSEvent?) {
      remove()
      token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        handler(event)
      }
    }

    func remove() {
      guard let token else { return }
      NSEvent.removeMonitor(token)
      self.token = nil
    }

    isolated deinit {
      remove()
    }
  }
#endif
