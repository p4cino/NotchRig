#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  struct WindowSnappingView: View {
    let model: WindowSnappingModel

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 5)

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        LazyVGrid(columns: columns, spacing: 6) {
          ForEach(SnapZone.allCases) { zone in
            Button {
              Task { _ = await model.snap(zone) }
            } label: {
              VStack(spacing: 3) {
                Image(systemName: zone.systemImage)
                  .font(.callout)
                Text(zone.shortTitle)
                  .font(.caption2)
              }
              .frame(maxWidth: .infinity)
              .padding(.vertical, 6)
            }
            .buttonStyle(.notch)
            .help(L10n.format("Snap to %@", zone.title))
          }
        }
        .notchCard()

        HStack {
          if let notice = model.notice {
            Text(notice)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          } else {
            Text(L10n.string("Use Command Palette or click a zone to snap the active window."))
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          Spacer()
          Toggle(
            L10n.string("Drag to top"),
            isOn: Binding(
              get: { model.isDragToTopEnabled },
              set: { enabled in
                Task { await model.setDragToTopEnabled(enabled) }
              }
            )
          )
          .toggleStyle(.switch)
          .controlSize(.small)
        }
      }
      .padding(4)
    }
  }
#endif
