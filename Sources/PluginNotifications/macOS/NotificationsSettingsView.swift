#if os(macOS)
  import SwiftUI

  struct NotificationsSettingsView: View {
    @Bindable var model: NotificationsModel
    @State private var draftBundleID = ""

    private var activeListMode: NotificationFilterMode? {
      switch model.settings.filterPolicy.mode {
      case .all: nil
      case .allowList: .allowList
      case .denyList: .denyList
      }
    }

    private var activeBundleIDs: [String] {
      switch model.settings.filterPolicy.mode {
      case .all: []
      case .allowList: model.settings.filterPolicy.allowList.sorted()
      case .denyList: model.settings.filterPolicy.denyList.sorted()
      }
    }

    var body: some View {
      Picker(L10n.string("Filter mode"), selection: $model.settings.filterPolicy.mode) {
        ForEach(NotificationFilterMode.allCases, id: \.self) { mode in
          Text(mode.displayName).tag(mode)
        }
      }
      .onChange(of: model.settings.filterPolicy.mode) { _, _ in
        draftBundleID = ""
      }

      if let listMode = activeListMode {
        VStack(alignment: .leading, spacing: 6) {
          HStack(spacing: 6) {
            TextField(
              L10n.string("Bundle ID (e.g. com.apple.mail)"),
              text: $draftBundleID
            )
            .textFieldStyle(.roundedBorder)
            .onSubmit { addDraft(to: listMode) }

            Button(L10n.string("Add")) { addDraft(to: listMode) }
              .disabled(NotificationFilterPolicy.normalizeBundleID(draftBundleID) == nil)
          }

          if activeBundleIDs.isEmpty {
            Text(
              listMode == .allowList
                ? L10n.string("Allow list is empty — all incoming notifications are blocked.")
                : L10n.string("Deny list is empty — no apps are blocked.")
            )
            .font(.caption)
            .foregroundStyle(.secondary)
          } else {
            ForEach(activeBundleIDs, id: \.self) { bundleID in
              HStack {
                Text(bundleID)
                  .font(.caption.monospaced())
                  .lineLimit(1)
                  .truncationMode(.middle)
                Spacer()
                Button(L10n.string("Remove"), systemImage: "xmark.circle.fill") {
                  model.removeBundleID(bundleID, from: listMode)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
              }
            }
          }
        }
      }

      Toggle(
        L10n.string("Show Live Activity for newest unread"),
        isOn: $model.settings.liveActivityEnabled
      )

      Stepper(
        L10n.format(
          "Live Activity duration: %lld s", Int(model.settings.liveActivityDurationSeconds)),
        value: $model.settings.liveActivityDurationSeconds,
        in: NotificationsSettings.liveActivityDurationRange,
        step: 1
      )
      .disabled(!model.settings.liveActivityEnabled)

      Stepper(
        L10n.format("Max queue size: %lld", model.settings.maxQueueSize),
        value: $model.settings.maxQueueSize,
        in: NotificationQueue.capacityRange,
        step: 5
      )

      Text(
        L10n.string(
          "macOS offers no public API to read notifications from third-party apps. Inline replies for iMessage and WhatsApp are likewise unavailable without private APIs or Full Disk Access. This plugin requests no Accessibility permission."
        )
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }

    private func addDraft(to listMode: NotificationFilterMode) {
      guard NotificationFilterPolicy.normalizeBundleID(draftBundleID) != nil else { return }
      _ = model.addBundleID(draftBundleID, to: listMode)
      draftBundleID = ""
    }
  }
#endif
