#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  struct NotificationsView: View {
    let model: NotificationsModel

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        headerRow
        ScrollView(.vertical) {
          if model.items.isEmpty {
            emptyState
          } else {
            LazyVStack(alignment: .leading, spacing: 6) {
              ForEach(model.items) { item in
                NotificationRowView(
                  item: item,
                  onMarkRead: { model.markRead(id: item.id) },
                  onDismiss: { model.dismiss(id: item.id) }
                )
              }
            }
            .padding(.bottom, 2)
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var headerRow: some View {
      HStack(spacing: 8) {
        Label(L10n.string("Notifications"), systemImage: "bell.badge")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)

        if model.unreadCount > 0 {
          Text("\(model.unreadCount)")
            .font(.caption2.weight(.semibold).monospacedDigit())
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.tint.opacity(0.8), in: Capsule())
            .foregroundStyle(.white)
        }

        Text(model.settings.filterPolicy.mode.displayName)
          .font(.caption2)
          .foregroundStyle(.secondary)
          .lineLimit(1)

        Spacer(minLength: 8)

        if model.unreadCount > 0 {
          Button(L10n.string("Read all"), action: model.markAllRead)
            .controlSize(.small)
        }
        if !model.items.isEmpty {
          Button(L10n.string("Clear"), action: model.dismissAll)
            .controlSize(.small)
        }
      }
      .frame(height: 22)
    }

    private var emptyState: some View {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 8) {
          Image(systemName: "bell.slash")
            .foregroundStyle(.secondary)
          Text(L10n.string("No notifications in queue"))
            .font(.callout.weight(.medium))
        }
        Text(
          L10n.string(
            "macOS provides no public API to read third-party app notifications. Notch Hub requests no Accessibility permission and uses no private APIs."
          )
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        Text(
          L10n.string(
            "This queue accepts notifications from opted-in local or future API sources.")
        )
        .font(.caption2)
        .foregroundStyle(.tertiary)
        .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .notchCard()
    }
  }

  private struct NotificationRowView: View {
    let item: NotificationItem
    let onMarkRead: () -> Void
    let onDismiss: () -> Void

    var body: some View {
      HStack(alignment: .top, spacing: 8) {
        Circle()
          .fill(item.isRead ? Color.clear : Color.accentColor)
          .frame(width: 6, height: 6)
          .padding(.top, 5)

        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 6) {
            Text(item.appName)
              .font(.caption2.weight(.semibold))
              .foregroundStyle(.secondary)
              .lineLimit(1)
            Text(item.receivedAt, style: .time)
              .font(.caption2.monospacedDigit())
              .foregroundStyle(.tertiary)
            Spacer(minLength: 4)
          }
          Text(item.title)
            .font(.caption.weight(.medium))
            .foregroundStyle(item.isRead ? .secondary : .primary)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
          if !item.body.isEmpty {
            Text(item.body)
              .font(.caption2)
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .truncationMode(.tail)
              .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
          }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

        HStack(spacing: 4) {
          if !item.isRead {
            Button(L10n.string("Mark read"), systemImage: "checkmark", action: onMarkRead)
              .labelStyle(.iconOnly)
              .controlSize(.small)
              .help(L10n.string("Mark as read"))
          }
          Button(L10n.string("Dismiss"), systemImage: "xmark", action: onDismiss)
            .labelStyle(.iconOnly)
            .controlSize(.small)
            .help(L10n.string("Dismiss"))
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
      .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .strokeBorder(.white.opacity(0.07))
      }
    }
  }
#endif
