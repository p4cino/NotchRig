#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  struct DisksView: View {
    let model: DisksModel

    var body: some View {
      let volumes = model.volumes
      VStack(spacing: 8) {
        if let notice = model.notice {
          NoticeBanner(notice: notice, dismiss: model.clearNotice)
        }
        if volumes.isEmpty {
          VStack(spacing: 6) {
            Image(systemName: "externaldrive")
              .font(.system(size: 28, weight: .medium))
              .foregroundStyle(.secondary)
            Text(L10n.string("No external drives"))
              .font(.headline)
              .lineLimit(1)
            Text(L10n.string("Drives and cards appear here when they connect."))
              .font(.callout)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          ScrollView(.vertical) {
            VStack(spacing: 8) {
              ForEach(volumes) { volume in
                VolumeRow(
                  volume: volume,
                  state: model.ejectStates[volume.mountPath],
                  eject: { model.eject(volume) },
                  dismissFailure: { model.dismissFailure(of: volume) }
                )
              }
            }
          }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .notchCard()
      .onAppear(perform: model.refreshIfStale)
    }
  }

  private struct NoticeBanner: View {
    let notice: DiskEjectNotice
    let dismiss: () -> Void

    var body: some View {
      HStack(spacing: 8) {
        Image(
          systemName: notice.isSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
        )
        .foregroundStyle(notice.isSuccess ? .green : .orange)
        Text("\(notice.volumeName): \(notice.text)")
          .font(.callout.weight(.medium))
          .lineLimit(1)
          .frame(minWidth: 0, alignment: .leading)
        Spacer(minLength: 0)
        Button(L10n.string("Dismiss"), systemImage: "xmark", action: dismiss)
          .labelStyle(.iconOnly)
          .buttonStyle(.notch)
      }
      .accessibilityElement(children: .combine)
    }
  }

  private struct VolumeRow: View {
    let volume: DiskVolume
    let state: DiskEjectState?
    let eject: () -> Void
    let dismissFailure: () -> Void

    var body: some View {
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 10) {
          Image(systemName: DiskFormatting.symbol(for: volume))
            .frame(width: 24)
          VStack(alignment: .leading, spacing: 2) {
            Text(volume.displayName)
              .font(.callout.weight(.medium))
              .lineLimit(1)
            Text(DiskFormatting.detail(volume))
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
            if let fraction = volume.usedFraction {
              ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.12))
                Capsule()
                  .fill(fraction > 0.9 ? Color.orange : Color.accentColor)
                  .scaleEffect(x: fraction, y: 1, anchor: .leading)
              }
              .clipShape(.capsule)
              .frame(height: 4)
            }
          }
          .frame(minWidth: 0, alignment: .leading)
          Spacer(minLength: 8)
          ejectButton
        }
        if case .failed(let message) = state {
          HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
            Text(message)
              .lineLimit(2)
              .frame(minWidth: 0, alignment: .leading)
            Spacer(minLength: 0)
            Button(L10n.string("Dismiss"), systemImage: "xmark", action: dismissFailure)
              .labelStyle(.iconOnly)
              .buttonStyle(.notch)
          }
          .font(.caption)
          .foregroundStyle(.orange)
        }
      }
      .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var ejectButton: some View {
      if state == .ejecting {
        HStack(spacing: 6) {
          ProgressView().controlSize(.small)
          Text(L10n.string("Ejecting…")).font(.caption)
        }
      } else {
        Button(L10n.string("Eject"), systemImage: "eject.fill", action: eject)
          .buttonStyle(.notch)
          .accessibilityLabel(L10n.format("Eject %@", volume.displayName))
      }
    }
  }
#endif
