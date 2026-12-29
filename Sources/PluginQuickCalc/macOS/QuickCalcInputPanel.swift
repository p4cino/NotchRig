#if os(macOS)
  import AppKit
  import MacInputPanelCore
  import SwiftUI

  /// Floating quick-input panel with live offline evaluation preview.
  /// Pressing Return copies the result to the clipboard and closes the panel.
  @MainActor
  final class QuickCalcInputPanelPresenter: QuickCalcPresenter {
    private static let width: CGFloat = 420
    private let presenter = FloatingSwiftUIPanelPresenter()

    func present(
      hideFromScreenCapture: Bool,
      evaluate:
        @escaping @MainActor (String) -> Result<QuickCalcResult, QuickCalcEngine.EngineError>,
      commit: @escaping @MainActor (QuickCalcResult) -> Void
    ) {
      let form = QuickCalcInputForm(
        evaluate: evaluate,
        commit: commit,
        onCommitted: { [weak self] in self?.dismiss() }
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

  private struct QuickCalcInputForm: View {
    let evaluate: @MainActor (String) -> Result<QuickCalcResult, QuickCalcEngine.EngineError>
    let commit: @MainActor (QuickCalcResult) -> Void
    let onCommitted: () -> Void

    @State private var expression = ""
    @State private var preview: Result<QuickCalcResult, QuickCalcEngine.EngineError>?
    @FocusState private var isFocused: Bool

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 8) {
          Image(systemName: "function")
            .foregroundStyle(.secondary)
          TextField(L10n.string("2+2, 10 km to mi, 50 USD to EUR"), text: $expression)
            .textFieldStyle(.plain)
            .font(.system(.title3, design: .monospaced))
            .focused($isFocused)
            .onSubmit(accept)
        }

        Group {
          switch preview {
          case .success(let result):
            HStack(spacing: 8) {
              Text(result.value)
                .font(.headline.monospaced())
              if let detail = result.detail {
                Text(detail)
                  .font(.caption)
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
              }
              Spacer(minLength: 4)
              Text(L10n.string("↵ Copy"))
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
          case .failure(let error) where !expression.trimmingCharacters(in: .whitespaces).isEmpty:
            Text(error.userMessage)
              .font(.caption)
              .foregroundStyle(.red)
              .lineLimit(1)
          default:
            Text(L10n.string("Offline math, unit, and currency conversion"))
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        .frame(height: 20)
      }
      .onAppear { isFocused = true }
      .onChange(of: expression) {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        preview = trimmed.isEmpty ? nil : evaluate(trimmed)
      }
    }

    private func accept() {
      let outcome = evaluate(expression)
      preview = outcome
      if case .success(let result) = outcome {
        commit(result)
        expression = ""
        preview = nil
        onCommitted()
      }
    }
  }
#endif
