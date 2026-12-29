#if os(macOS)
  import AppKit
  import NotchPluginSDK
  import SwiftUI

  struct DownloadsView: View {
    let model: DownloadsModel

    var body: some View {
      VStack(spacing: 10) {
        switch model.access {
        case .granted:
          content
        case .notConnected:
          AccessPrompt(model: model)
        case .denied, .unavailable:
          AccessProblem(model: model)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .onAppear { model.refreshAvailability() }
    }

    @ViewBuilder private var content: some View {
      if model.downloads.isEmpty, model.recent.isEmpty {
        Label(L10n.string("No downloads in progress"), systemImage: "arrow.down.circle")
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView(.horizontal) {
          LazyHStack(spacing: 8) {
            ForEach(model.downloads) { RunningDownloadView(download: $0) }
            ForEach(model.recent.reversed()) { FinishedDownloadView(item: $0, model: model) }
          }
        }
        .scrollIndicators(.never)
        if !model.recent.isEmpty {
          Button(L10n.string("Clear"), systemImage: "trash", action: model.clearRecent)
            .buttonStyle(.notch)
            .controlSize(.small)
        }
      }
    }
  }

  private struct RunningDownloadView: View {
    let download: TrackedDownload

    var body: some View {
      VStack(spacing: 4) {
        Image(systemName: "arrow.down.circle")
          .font(.title2)
          .accessibilityHidden(true)
        Text(download.title)
          .font(.caption)
          .lineLimit(1)
          .truncationMode(.middle)
        if let fraction = download.fraction {
          ProgressView(value: fraction)
          Text(
            L10n.format(
              "%@ of %@", ByteSize.format(download.received),
              ByteSize.format(download.expected ?? 0))
          )
          .font(.caption2)
          .foregroundStyle(.secondary)
        } else {
          // The browser does not say how big the file will be, so there is no percentage.
          ProgressView()
            .progressViewStyle(.linear)
          Text(ByteSize.format(download.received))
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
      }
      .padding(8)
      .frame(width: 140)
      .notchCard()
    }
  }

  /// A finished file. Drag it into another app to hand over the original.
  private struct FinishedDownloadView: View {
    let item: RecentDownload
    let model: DownloadsModel

    var body: some View {
      VStack(spacing: 2) {
        summary
          .opacity(item.isMissing ? 0.5 : 1)
          .overlay {
            if !item.isMissing {
              FileDragSource { [model, id = item.id] in model.availableURL(for: id) }
            }
          }
          .help(item.isMissing ? L10n.string("The file is no longer in Downloads") : item.name)
        HStack(spacing: 8) {
          Button(L10n.string("Reveal in Finder"), systemImage: "magnifyingglass") {
            model.reveal(item.id)
          }
          .disabled(item.isMissing)
          Button(L10n.string("Remove from List"), systemImage: "xmark") { model.dismiss(item.id) }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .controlSize(.small)
      }
      .padding(4)
      .frame(width: 100)
    }

    private var summary: some View {
      VStack(spacing: 2) {
        Image(nsImage: NSWorkspace.shared.icon(forFile: model.fileLocation(of: item).path))
          .resizable()
          .frame(width: 36, height: 36)
          .accessibilityHidden(true)
        Text(item.name)
          .font(.caption)
          .lineLimit(1)
          .truncationMode(.middle)
        Text(
          item.isMissing
            ? L10n.string("Moved or deleted")
            : item.size.map(ByteSize.format) ?? L10n.string("Folder")
        )
        .font(.caption2)
        .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity)
    }
  }

  private struct AccessPrompt: View {
    let model: DownloadsModel

    var body: some View {
      VStack(spacing: 8) {
        Label(L10n.string("Show downloads in the notch"), systemImage: "arrow.down.circle")
        Text(
          L10n.string(
            "macOS protects the Downloads folder, so it asks once. Notch Hub then watches only the names and sizes of files being downloaded. It never reads their contents."
          )
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        Button(L10n.string("Connect Downloads Folder"), action: model.connect)
          .buttonStyle(.notchProminent)
          .disabled(model.isConnecting)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private struct AccessProblem: View {
    let model: DownloadsModel

    var body: some View {
      VStack(spacing: 8) {
        if model.access == .denied {
          Label(L10n.string("Downloads folder access is off"), systemImage: "lock")
          Text(
            L10n.string(
              "Allow Notch Hub under Privacy & Security › Files & Folders › Downloads Folder, then check again."
            )
          )
          .font(.caption)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          HStack {
            Button(L10n.string("Open Settings"), action: model.openPrivacySettings)
              .buttonStyle(.notchProminent)
            Button(L10n.string("Check Again"), action: model.connect)
          }
        } else {
          Label(
            L10n.string("The Downloads folder is not available"), systemImage: "questionmark.folder"
          )
          Button(L10n.string("Check Again"), action: model.connect)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
#endif
