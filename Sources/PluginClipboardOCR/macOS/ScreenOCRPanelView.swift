#if os(macOS)
  import SwiftUI

  /// The progress, permission help, error or result of "Recognize Text from Screen". It replaces the
  /// history list while a run is not idle, and every control is pinned so the text scrolls alone.
  struct ScreenOCRPanelView: View {
    @Bindable var screenOCR: ScreenOCRModel

    var body: some View {
      VStack(alignment: .leading, spacing: 6) {
        switch screenOCR.state {
        case .idle:
          EmptyView()
        case .requestingPermission:
          progress(
            L10n.string(
              "Notch Hub needs Screen Recording to read the area you select. It stays on this Mac."
            )
          )
        case .selecting:
          progress(L10n.string("Drag over the text on your screen. Esc cancels."))
        case .recognizing:
          progress(L10n.string("Recognizing text…"))
        case .failed(.permissionDenied):
          permissionHelp
        case .failed(let failure):
          failureView(failure)
        case .result(let result):
          resultView(result)
        }
      }
      .padding(8)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(
        .white.opacity(0.05),
        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
      )
    }

    private func progress(_ message: String) -> some View {
      HStack(spacing: 8) {
        ProgressView()
          .controlSize(.small)
        Text(message)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(2)
          .frame(minWidth: 0, alignment: .leading)
        Spacer(minLength: 4)
        Button(L10n.string("Cancel"), action: screenOCR.cancel)
          .controlSize(.small)
          .buttonStyle(.notch)
      }
      .frame(maxHeight: .infinity, alignment: .center)
    }

    private var permissionHelp: some View {
      VStack(alignment: .leading, spacing: 6) {
        Label(L10n.string("Screen Recording is off"), systemImage: "lock.rectangle")
          .font(.caption.weight(.semibold))
        Text(
          L10n.string(
            "Notch Hub reads the area you select on this Mac only. The image is never saved or sent anywhere. Allow Screen Recording for Notch Hub in System Settings, then try again. If you just allowed it, restart Notch Hub."
          )
        )
        .font(.caption2)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        HStack(spacing: 6) {
          Button(L10n.string("Open System Settings"), action: screenOCR.openSystemSettings)
            .controlSize(.small)
            .buttonStyle(.notchProminent)
          Button(L10n.string("Try Again"), action: screenOCR.recognizeFromScreen)
            .controlSize(.small)
            .buttonStyle(.notch)
          Spacer(minLength: 4)
          closeButton
        }
      }
    }

    private func failureView(_ failure: ScreenOCRFailure) -> some View {
      VStack(alignment: .leading, spacing: 6) {
        Label(failure.message, systemImage: "exclamationmark.triangle")
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        HStack(spacing: 6) {
          Button(L10n.string("Try Again"), action: screenOCR.recognizeFromScreen)
            .controlSize(.small)
            .buttonStyle(.notchProminent)
          Spacer(minLength: 4)
          closeButton
        }
      }
    }

    private func resultView(_ result: ScreenOCRText) -> some View {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 8) {
          Label(
            result.lineCount == 1
              ? L10n.string("1 line") : L10n.format("%lld lines", result.lineCount),
            systemImage: "text.viewfinder"
          )
          .font(.caption.weight(.semibold))
          .lineLimit(1)
          Toggle(L10n.string("Join lines"), isOn: $screenOCR.joinsLines)
            .toggleStyle(.checkbox)
            .controlSize(.small)
            .font(.caption)
          Spacer(minLength: 4)
          closeButton
        }
        ScrollView(.vertical) {
          Text(screenOCR.displayText ?? "")
            .font(.caption)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .frame(minWidth: 0)
        }
        .scrollIndicators(.hidden)
        .frame(maxHeight: .infinity)
        HStack(spacing: 6) {
          Button(
            screenOCR.isCopied ? L10n.string("Copied") : L10n.string("Copy"),
            systemImage: screenOCR.isCopied ? "checkmark" : "doc.on.doc",
            action: screenOCR.copy
          )
          .controlSize(.small)
          .buttonStyle(.notchProminent)
          Button(L10n.string("Select Again"), systemImage: "viewfinder.rectangular") {
            screenOCR.recognizeFromScreen()
          }
          .controlSize(.small)
          .buttonStyle(.notch)
          Spacer(minLength: 4)
          Text(L10n.string("Nothing is saved or sent."))
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .lineLimit(1)
        }
      }
    }

    private var closeButton: some View {
      Button(L10n.string("Close"), systemImage: "xmark", action: screenOCR.dismiss)
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .controlSize(.small)
        .foregroundStyle(.secondary)
        .help(L10n.string("Close"))
    }
  }
#endif
