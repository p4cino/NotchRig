#if os(macOS)
  import AppKit
  import NotchPluginSDK
  import SwiftUI

  struct LANShareView: View {
    let model: LANShareModel

    var body: some View {
      VStack(spacing: 8) {
        switch model.state {
        case .idle:
          idleView
        case .starting(let session):
          startingView(session)
        case .sharing(let session, let url, let qrPNGData, let downloadCount):
          sharingView(
            session: session,
            url: url,
            qrPNGData: qrPNGData,
            downloadCount: downloadCount
          )
        }

        if let notice = model.notice {
          HStack(spacing: 6) {
            Label(notice, systemImage: "info.circle")
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(2)
              .layoutPriority(0)
              .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
              .help(notice)
            Button(L10n.string("Dismiss"), systemImage: "xmark") {
              model.dismissNotice()
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .controlSize(.mini)
            .layoutPriority(1)
          }
          .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
      }
      .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
    }

    private var idleView: some View {
      VStack(spacing: 6) {
        Label(L10n.string("Drop a file to share on local Wi-Fi"), systemImage: "qrcode")
          .foregroundStyle(.secondary)
        Text(
          L10n.string(
            "Starts a temporary, token-gated local HTTP link with a QR code. Zero cloud.")
        )
        .font(.caption2)
        .foregroundStyle(.tertiary)
        .multilineTextAlignment(.center)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .overlay {
        RoundedRectangle(cornerRadius: 12)
          .strokeBorder(.tertiary, style: StrokeStyle(lineWidth: 1, dash: [5]))
      }
    }

    private func startingView(_ session: LANShareSessionSummary) -> some View {
      VStack(spacing: 8) {
        ProgressView()
          .controlSize(.small)
        Text(L10n.format("Starting local server for %@…", session.displayName))
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
          .layoutPriority(0)
          .frame(minWidth: 0, maxWidth: .infinity)
        Button(L10n.string("Cancel"), systemImage: "stop.circle", role: .destructive) {
          model.stopSharing(reason: .userCancelled)
        }
        .buttonStyle(.notch)
        .controlSize(.small)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .notchCard()
    }

    private func sharingView(
      session: LANShareSessionSummary,
      url: URL,
      qrPNGData: Data?,
      downloadCount: Int
    ) -> some View {
      HStack(alignment: .center, spacing: 12) {
        qrCodeView(qrPNGData)

        VStack(alignment: .leading, spacing: 5) {
          Text(session.displayName)
            .font(.callout.weight(.semibold))
            .lineLimit(1)
            .truncationMode(.middle)
            .layoutPriority(0)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

          HStack(spacing: 8) {
            Text(LANShareByteFormat.string(from: session.byteCount))
            Text("·")
            Text("\(session.interfaceName) \(session.ipAddress)")
          }
          .font(.caption2)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

          Text(url.absoluteString)
            .font(.caption2.monospaced())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .layoutPriority(0)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .help(url.absoluteString)

          HStack(spacing: 8) {
            Label {
              Text(
                timerInterval: min(session.startedAt, session.expiresAt)...session.expiresAt,
                countsDown: true
              )
              .monospacedDigit()
            } icon: {
              Image(systemName: "timer")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)

            if !model.preferences.expireAfterSingleDownload && downloadCount > 0 {
              Text(L10n.format("· %lld downloaded", downloadCount))
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
          }

          HStack(spacing: 8) {
            Button(
              model.didCopyURL ? L10n.string("Copied") : L10n.string("Copy URL"),
              systemImage: model.didCopyURL ? "checkmark" : "doc.on.doc"
            ) {
              model.copyURL()
            }
            .buttonStyle(.notch)
            .controlSize(.small)

            Button(L10n.string("Stop"), systemImage: "stop.fill", role: .destructive) {
              model.stopSharing(reason: .userCancelled)
            }
            .buttonStyle(.notchProminent)
            .controlSize(.small)
          }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
      }
      .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
      .notchCard()
    }

    @ViewBuilder
    private func qrCodeView(_ pngData: Data?) -> some View {
      if let pngData, let image = NSImage(data: pngData) {
        Image(nsImage: image)
          .interpolation(.none)
          .resizable()
          .scaledToFit()
          .frame(width: 96, height: 96)
          .background(.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
          .accessibilityLabel(L10n.string("QR code for local download link"))
      } else {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .fill(.white.opacity(0.08))
          .frame(width: 96, height: 96)
          .overlay {
            Image(systemName: "qrcode")
              .font(.title)
              .foregroundStyle(.secondary)
          }
      }
    }
  }
#endif
