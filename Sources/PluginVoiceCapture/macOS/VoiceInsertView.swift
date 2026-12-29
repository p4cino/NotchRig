#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  /// "Dictation ready" card: insert the transcript into the app dictation started in.
  struct VoiceInsertCard: View {
    let insertion: VoiceInsertionModel

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 6) {
          Image(systemName: "text.cursor")
          Text(L10n.string("Dictation ready"))
            .font(.subheadline.weight(.semibold))
          Spacer(minLength: 8)
          if let name = insertion.targetName {
            Text(name)
              .font(.caption2)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }
        if let preview = insertion.previewText {
          Text(preview)
            .font(.callout)
            .lineLimit(2)
            .frame(minWidth: 0, alignment: .leading)
        }
        stateRow
        if let notice = insertion.clipboardNotice {
          Text(notice)
            .font(.caption2)
            .foregroundStyle(.orange)
        }
      }
    }

    @ViewBuilder private var stateRow: some View {
      switch insertion.state {
      case .idle, .inserted:
        HStack(spacing: 8) {
          Button(
            L10n.string("Insert into Active App"), systemImage: "text.insert",
            action: insertion.insert
          )
          .buttonStyle(.notchProminent)
          Button(L10n.string("Discard"), systemImage: "xmark", action: insertion.discard)
        }
      case .requestingPermission:
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text(L10n.string("Waiting for Accessibility access…"))
            .font(.caption)
        }
      case .inserting:
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text(L10n.string("Inserting…"))
            .font(.caption)
        }
      case .needsConfirmation(let current):
        VStack(alignment: .leading, spacing: 6) {
          Label(
            L10n.format("Target changed: %@ is in front now.", current.name),
            systemImage: "exclamationmark.triangle.fill"
          )
          .font(.caption)
          .foregroundStyle(.orange)
          .lineLimit(2)
          HStack(spacing: 8) {
            Button(
              L10n.format("Insert into %@", current.name), systemImage: "checkmark",
              action: insertion.confirmChangedTarget
            )
            .buttonStyle(.notchProminent)
            Button(L10n.string("Discard"), systemImage: "xmark", action: insertion.discard)
          }
        }
      case .failed(let error):
        VStack(alignment: .leading, spacing: 6) {
          Label(error.userMessage, systemImage: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(.orange)
            .lineLimit(3)
          HStack(spacing: 8) {
            if error.offersAccessibilitySettings {
              Button(
                L10n.string("Open Accessibility Settings"), systemImage: "gearshape",
                action: insertion.openAccessibilitySettings
              )
            }
            Button(L10n.string("Insert"), systemImage: "text.insert", action: insertion.insert)
              .buttonStyle(.notchProminent)
            Button(L10n.string("Discard"), systemImage: "xmark", action: insertion.discard)
          }
        }
      }
    }
  }

  /// Confirmation row shown after a successful insertion.
  struct VoiceInsertedRow: View {
    let method: VoiceInsertMethod
    let notice: String?

    var body: some View {
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 10) {
          Image(systemName: "checkmark.circle.fill")
            .foregroundStyle(.green)
          Text(L10n.format("Inserted using %@.", method.title))
            .font(.subheadline)
          Spacer()
        }
        if let notice {
          Label(notice, systemImage: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(.orange)
            .lineLimit(2)
        }
      }
    }
  }

  /// Settings of the insert-into-active-app feature.
  struct VoiceInsertSettingsSection: View {
    @Bindable var insertion: VoiceInsertionModel

    var body: some View {
      VStack(alignment: .leading, spacing: 6) {
        Text(L10n.string("Insert into Active App"))
          .font(.caption.weight(.semibold))
        Toggle(
          L10n.string("Insert automatically after dictation"),
          isOn: $insertion.preferences.insertAutomaticallyAfterDictation
        )
        Text(
          L10n.string(
            "Off by default. Even when on, nothing is inserted into another app than the one you dictated in without a confirmation, and Accessibility access is only requested after you press Insert once."
          )
        )
        .font(.caption2)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)

        Toggle(
          L10n.string("Allow clipboard paste as a fallback"),
          isOn: $insertion.preferences.allowClipboardPasteFallback
        )
        Text(
          L10n.string(
            "Off by default. For apps that do not accept text through Accessibility, Notch Hub briefly puts the text on the clipboard (marked so clipboard managers skip it), presses ⌘V and restores your previous clipboard about a second later, unless you copied something else meanwhile. Password fields are never filled. In apps that expose no accessibility information the field cannot be checked, so Notch Hub then relies on macOS Secure Input, which password fields normally switch on."
          )
        )
        .font(.caption2)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
#endif
