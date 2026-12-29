#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  struct VoiceCaptureView: View {
    let model: VoiceCaptureModel

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        header
        contentCard
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .notchCard()
    }

    private var header: some View {
      HStack(spacing: 8) {
        Label(L10n.string("Voice Capture"), systemImage: "mic")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
        Spacer(minLength: 8)
        Text(badgeText)
          .font(.caption2.weight(.medium))
          .foregroundStyle(.secondary)
      }
    }

    private var badgeText: String {
      let lang = model.preferences.language.title
      let engine = model.preferences.engine == .appleSpeech ? "Apple Speech" : "whisper.cpp"
      if model.isHotkeyRegistered {
        return "\(engine) · \(lang) · ⌥ Space"
      }
      return "\(engine) · \(lang)"
    }

    @ViewBuilder private var contentCard: some View {
      if model.insertion.hasPending {
        VoiceInsertCard(insertion: model.insertion)
      } else if case .inserted(let method) = model.insertion.state {
        VoiceInsertedRow(method: method, notice: model.insertion.clipboardNotice)
      } else {
        phaseCard
      }
    }

    @ViewBuilder private var phaseCard: some View {
      switch model.phase {
      case .idle:
        idleContent
      case .listening(let partial):
        listeningContent(partial: partial)
      case .transcribing:
        HStack(spacing: 10) {
          ProgressView()
            .controlSize(.small)
          Text(L10n.string("Processing offline…"))
            .font(.subheadline)
          Spacer()
          Button(L10n.string("Cancel"), systemImage: "xmark", action: model.cancel)
        }
      case .awaitingConfirmation(let intent, let expiresAt):
        confirmationContent(intent: intent, expiresAt: expiresAt)
      case .executing(let intent):
        HStack(spacing: 10) {
          ProgressView()
            .controlSize(.small)
          Text(L10n.format("Saving %@…", intent.kind.displayTitle))
            .font(.subheadline)
        }
      case .completed(let message):
        HStack(spacing: 10) {
          Image(systemName: "checkmark.circle.fill")
            .foregroundStyle(.green)
          Text(message)
            .font(.subheadline)
            .lineLimit(2)
          Spacer()
          Button(L10n.string("New"), systemImage: "mic.fill", action: model.beginCapture)
            .buttonStyle(.notchProminent)
        }
      case .failed(let error):
        VStack(alignment: .leading, spacing: 8) {
          Label(error.userMessage, systemImage: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(.orange)
            .lineLimit(3)
          HStack(spacing: 8) {
            Button(L10n.string("Try Again"), systemImage: "mic.fill", action: model.retryCapture)
              .buttonStyle(.notchProminent)
            if model.workspace.isOpen {
              Button(
                L10n.string("Back to Note"), systemImage: "text.alignleft", action: model.cancel)
            }
          }
        }
      }
    }

    @ViewBuilder private var idleContent: some View {
      if model.workspace.isOpen {
        VoiceTranscriptView(model: model)
      } else {
        startContent
      }
    }

    private var startContent: some View {
      VStack(alignment: .leading, spacing: 8) {
        Text(
          L10n.string(
            "Speak a command in Polish or English, or record a note of up to 30 seconds. Audio stays on this Mac."
          )
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(2)
        HStack(spacing: 8) {
          Button(
            L10n.string("Start Listening"), systemImage: "mic.fill", action: model.beginCapture
          )
          .buttonStyle(.notchProminent)
          Button(L10n.string("Dictate"), systemImage: "text.cursor", action: model.beginDictation)
          Button(L10n.string("Record Note"), systemImage: "waveform", action: model.beginRecording)
          if model.hotkeyConflict {
            Text(L10n.string("⌥ Space conflict"))
              .font(.caption2)
              .foregroundStyle(.orange)
          }
        }
      }
    }

    private func listeningContent(partial: String) -> some View {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 8) {
          Image(systemName: "waveform")
            .foregroundStyle(.red)
          Text(partial.isEmpty ? L10n.string("Listening…") : partial)
            .font(.subheadline)
            .lineLimit(2)
        }
        HStack(spacing: 8) {
          Button(
            L10n.string("Done"), systemImage: "stop.circle.fill", action: model.finishListening
          )
          .buttonStyle(.notchProminent)
          Button(L10n.string("Cancel"), systemImage: "xmark", action: model.cancel)
        }
      }
    }

    private func confirmationContent(intent: VoiceIntent, expiresAt: Date) -> some View {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 6) {
          Image(systemName: intent.kind.systemImage)
          Text(L10n.format("Confirm %@", intent.kind.displayTitle))
            .font(.subheadline.weight(.semibold))
          Spacer()
          Text(timerInterval: Date()...max(Date(), expiresAt), countsDown: true)
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        Text(intent.title)
          .font(.callout)
          .lineLimit(2)
        if let date = intent.date {
          Text("\(date, style: .date) · \(date, style: .time)")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        HStack(spacing: 8) {
          Button(L10n.string("Confirm"), systemImage: "checkmark", action: model.confirm)
            .buttonStyle(.notchProminent)
          Button(L10n.string("Cancel"), systemImage: "xmark", action: model.cancel)
        }
      }
    }
  }
#endif
