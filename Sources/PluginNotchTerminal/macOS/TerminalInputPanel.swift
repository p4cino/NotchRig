#if os(macOS)
  import AppKit
  import MacInputPanelCore
  import SwiftUI

  /// Floating command input panel matching `PluginTasksPlanner`'s `QuickAddPanel` pattern.
  ///
  /// The notch host window is non-activating and cannot hold keyboard focus for arbitrary typing.
  /// This borderless panel accepts keystrokes cleanly and closes on Escape, submit, or resignKey.
  @MainActor
  final class TerminalInputPanelPresenter: TerminalCommandPresenter {
    private static let width: CGFloat = 460
    private let presenter = FloatingSwiftUIPanelPresenter()

    func present(
      shellModeEnabled: Bool,
      hideFromScreenCapture: Bool,
      workingDirectory: String,
      submit: @escaping @MainActor (String) -> String?
    ) {
      let form = TerminalInputForm(
        shellModeEnabled: shellModeEnabled,
        workingDirectory: workingDirectory,
        submit: submit,
        onAccepted: { [weak self] in self?.dismiss() }
      )
      .padding(14)
      .frame(width: Self.width)
      .background(.regularMaterial, in: .rect(cornerRadius: 14))

      presenter.present(
        content: form,
        isHiddenFromScreenCapture: hideFromScreenCapture,
        onClose: { [weak self] in self?.dismiss() }
      )
    }

    func dismiss() {
      presenter.dismiss()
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
          TextField(L10n.string("Command (e.g. git status)"), text: $command)
            .textFieldStyle(.plain)
            .font(.system(.body, design: .monospaced))
            .focused($isFocused)
            .onSubmit(run)
        }

        HStack(spacing: 8) {
          if shellModeEnabled {
            Label(
              L10n.string("Shell Mode (/bin/zsh -c)"),
              systemImage: "exclamationmark.triangle.fill"
            )
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.orange)
          } else {
            Label(L10n.string("Direct argv"), systemImage: "lock.shield")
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
#endif
