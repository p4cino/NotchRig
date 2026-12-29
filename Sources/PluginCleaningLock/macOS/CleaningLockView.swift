#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  struct CleaningLockView: View {
    @Bindable var model: CleaningLockModel

    var body: some View {
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 10) {
          Image(systemName: model.isLocked ? "lock.shield.fill" : "lock.shield")
            .font(.title2)
            .foregroundStyle(model.isLocked ? .orange : .primary)
          VStack(alignment: .leading, spacing: 2) {
            Text(
              model.isLocked ? L10n.string("Cleaning Lock Active") : L10n.string("Cleaning Lock")
            )
            .font(.headline)
            Text(
              L10n.string(
                "Blocks keyboard and mouse input safely. Press Esc 5× within 5s to unlock.")
            )
            .font(.caption)
            .foregroundStyle(.secondary)
          }
          Spacer()
        }

        if let notice = model.notice {
          Text(notice)
            .font(.caption)
            .foregroundStyle(.secondary)
        }

        HStack {
          if case .locked(_, let autoUnlockAt, let escapeCount) = model.state {
            VStack(alignment: .leading, spacing: 2) {
              TimelineView(.periodic(from: .now, by: 0.5)) { context in
                let remaining = max(0, Int(ceil(autoUnlockAt.timeIntervalSince(context.date))))
                Text(L10n.format("Auto-unlocks in %llds", remaining))
                  .font(.callout.monospacedDigit())
              }
              if escapeCount > 0 {
                Text(
                  L10n.format(
                    "%lld/%lld Esc presses", escapeCount, CleaningLockEscapeTracker.requiredPresses)
                )
                .font(.caption.monospacedDigit())
                .foregroundStyle(.orange)
              }
            }
            Spacer()
            Button(L10n.string("Unlock")) {
              model.unlock(reason: .userAction)
            }
            .buttonStyle(.notchProminent)
          } else {
            Text(L10n.format("Safety timeout: %llds", model.configuration.autoUnlockSeconds))
              .font(.caption.monospacedDigit())
              .foregroundStyle(.secondary)
            Spacer()
            Button(L10n.string("Start Cleaning Lock")) {
              Task { await model.startLock() }
            }
            .buttonStyle(.notchProminent)
          }
        }
        .notchCard()
      }
      .padding(4)
    }
  }
#endif
