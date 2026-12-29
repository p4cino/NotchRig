#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  struct KeepAwakeView: View {
    @Bindable var model: KeepAwakeModel

    var body: some View {
      HStack(spacing: 12) {
        statusCard
        presetsCard
      }
    }

    private var statusCard: some View {
      VStack(alignment: .leading, spacing: 0) {
        HStack {
          Label(
            L10n.string("Keep Awake"),
            systemImage: model.isActive ? "cup.and.saucer.fill" : "cup.and.saucer"
          )
          .font(.caption.weight(.semibold))
          Spacer(minLength: 8)
          Text(model.session?.mode.title ?? L10n.string("Off"))
            .font(.caption)
        }
        .foregroundStyle(.secondary)
        .frame(height: 16)

        Spacer(minLength: 4)

        statusReadout
          .font(.system(size: 40, weight: .medium, design: .rounded).monospacedDigit())
          .minimumScaleFactor(0.6)
          .lineLimit(1)

        if let error = model.lastError {
          Text(error)
            .font(.caption)
            .foregroundStyle(.red)
            .lineLimit(2)
            .padding(.top, 2)
        }

        Spacer(minLength: 4)

        HStack(spacing: 8) {
          Button(
            model.isActive ? L10n.string("Turn Off") : L10n.string("Keep Awake"),
            systemImage: model.isActive ? "power" : "cup.and.saucer.fill",
            action: model.toggle
          )
          .buttonStyle(.notchProminent)

          if model.session?.endsAt != nil {
            Button("+15m", systemImage: "plus.circle") {
              model.extend()
            }
          }
        }
        .lineLimit(1)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      .notchCard()
    }

    @ViewBuilder private var statusReadout: some View {
      if let session = model.session {
        if let endsAt = session.endsAt {
          Text(timerInterval: min(session.startedAt, endsAt)...endsAt, countsDown: true)
        } else {
          Text(L10n.string("Awake"))
        }
      } else {
        Text(L10n.string("Idle"))
          .foregroundStyle(.secondary)
      }
    }

    private var presetsCard: some View {
      VStack(alignment: .leading, spacing: 0) {
        HStack {
          Label(L10n.string("Presets"), systemImage: "clock")
            .font(.caption.weight(.semibold))
          Spacer(minLength: 8)
        }
        .foregroundStyle(.secondary)
        .frame(height: 16)

        Spacer(minLength: 6)

        VStack(alignment: .leading, spacing: 8) {
          HStack(spacing: 8) {
            presetButton(.fifteenMinutes)
            presetButton(.thirtyMinutes)
          }
          HStack(spacing: 8) {
            presetButton(.oneHour)
            presetButton(.indefinite)
          }
        }

        Spacer(minLength: 8)

        Picker(L10n.string("Mode"), selection: $model.preferences.mode) {
          ForEach(KeepAwakeMode.allCases) { mode in
            Text(mode.title)
              .lineLimit(1)
              .tag(mode)
          }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
      }
      .lineLimit(1)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      .notchCard()
    }

    private func presetButton(_ preset: KeepAwakePreset) -> some View {
      let isSelected = model.session?.preset == preset
      let style: NotchButtonStyle = isSelected ? .notchProminent : .notch
      return Button(preset.shortLabel) {
        model.activate(preset: preset)
      }
      .buttonStyle(style)
    }
  }
#endif
