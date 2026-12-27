#if os(macOS)
  import AppKit
  import SwiftUI

  /// Floating command input panel matching `PluginTasksPlanner`'s `QuickAddPanel` pattern.
  ///
  /// The notch host window is non-activating and cannot hold keyboard focus for arbitrary typing.
  /// This borderless panel accepts keystrokes cleanly and closes on Escape, submit, or resignKey.
  @MainActor
  final class TerminalInputPanelPresenter: TerminalCommandPresenter {
    private static let width: CGFloat = 460
    private var panel: TerminalInputPanel?

    func present(
      shellModeEnabled: Bool,
      hideFromScreenCapture: Bool,
      workingDirectory: String,
      submit: @escaping @MainActor (String) -> String?
    ) {
      dismiss()
      let panel = TerminalInputPanel(hideFromScreenCapture: hideFromScreenCapture)
      let form = TerminalInputForm(
        shellModeEnabled: shellModeEnabled,
        workingDirectory: workingDirectory,
        submit: submit,
        onAccepted: { [weak self] in self?.dismiss() }
      )
      .padding(14)
      .frame(width: Self.width)
      .background(.regularMaterial, in: .rect(cornerRadius: 14))

      let hosting = NSHostingView(rootView: form)
      panel.contentView = hosting
      panel.setContentSize(hosting.fittingSize)
      panel.onClose = { [weak self] in self?.dismiss() }
      position(panel)
      self.panel = panel
      panel.makeKeyAndOrderFront(nil)
    }

    func dismiss() {
      guard let panel else { return }
      self.panel = nil
      panel.onClose = {}
      panel.contentView = nil
      panel.orderOut(nil)
    }

    private func position(_ panel: NSPanel) {
      let pointer = NSEvent.mouseLocation
      let screen =
        NSScreen.screens.first { $0.frame.contains(pointer) }
        ?? NSScreen.main
        ?? NSScreen.screens.first
      guard let frame = screen?.visibleFrame else { return }
      let size = panel.frame.size
      panel.setFrameOrigin(
        CGPoint(x: frame.midX - size.width / 2, y: frame.maxY - size.height - 80))
    }
  }

  private struct TerminalInputForm: View {
    let shellModeEnabled: Bool
    let workingDirectory: String
    let submit: @MainActor (String) -> String?
    let onAccepted: () -> Void

    @State private var command = ""
    @State private var errorMessage: String?
    @FocusState private var isFocused: Bool

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 8) {
          Image(systemName: "terminal")
            .foregroundStyle(.secondary)
          TextField("Command (e.g. git status)", text: $command)
            .textFieldStyle(.plain)
            .font(.system(.body, design: .monospaced))
            .focused($isFocused)
            .onSubmit(run)
        }

        HStack(spacing: 8) {
          if shellModeEnabled {
            Label("Shell Mode (/bin/zsh -c)", systemImage: "exclamationmark.triangle.fill")
              .font(.caption2.weight(.semibold))
              .foregroundStyle(.orange)
          } else {
            Label("Direct argv", systemImage: "lock.shield")
              .font(.caption2)
              .foregroundStyle(.secondary)
          }
          Spacer(minLength: 8)
          Text(workingDirectory)
            .font(.caption2.monospaced())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.head)
        }

        Text(errorMessage ?? " ")
          .font(.caption)
          .foregroundStyle(.red)
          .lineLimit(2)
      }
      .onAppear { isFocused = true }
      .onChange(of: command) { errorMessage = nil }
    }

    private func run() {
      if let reason = submit(command) {
        errorMessage = reason
      } else {
        command = ""
        errorMessage = nil
        onAccepted()
      }
    }
  }

  private final class TerminalInputPanel: NSPanel {
    var onClose: () -> Void = {}

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(hideFromScreenCapture: Bool) {
      super.init(
        contentRect: .zero,
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: true
      )
      level = .floating
      collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
      backgroundColor = .clear
      isOpaque = false
      hasShadow = true
      sharingType = hideFromScreenCapture ? .none : .readOnly
      hidesOnDeactivate = false
      isReleasedWhenClosed = false
      animationBehavior = .none
    }

    override func cancelOperation(_ sender: Any?) {
      onClose()
    }

    override func resignKey() {
      super.resignKey()
      onClose()
    }
  }
#endif
