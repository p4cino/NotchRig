#if os(macOS)
  import AppKit
  import SwiftUI

  struct FileShelfView: View {
    let model: FileShelfModel

    var body: some View {
      VStack(spacing: 10) {
        stagedFiles
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        if let notice = model.notice {
          Label(notice, systemImage: "exclamationmark.triangle")
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .help(notice)
        }
        HStack(spacing: 12) {
          PinnedFoldersView(model: model)
          actions
        }
      }
      .onAppear { model.refreshStatuses() }
    }

    @ViewBuilder private var stagedFiles: some View {
      if model.items.isEmpty {
        Label(L10n.string("Drop files here"), systemImage: "tray.and.arrow.down")
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .overlay {
            RoundedRectangle(cornerRadius: 12)
              .strokeBorder(.tertiary, style: StrokeStyle(lineWidth: 1, dash: [5]))
          }
      } else {
        ScrollView(.horizontal) {
          LazyHStack(spacing: 8) {
            ForEach(model.items) { StagedFileView(item: $0, model: model) }
          }
        }
        .scrollIndicators(.never)
      }
    }

    @ViewBuilder private var actions: some View {
      if let job = model.archiveJob {
        ProgressView()
          .controlSize(.small)
        Text(job.kind == .zip ? L10n.string("Archiving…") : L10n.string("Expanding…"))
          .font(.caption)
        Button(L10n.string("Cancel"), action: model.cancelArchiveJob)
      } else if !model.items.isEmpty {
        Button("AirDrop", systemImage: "square.and.arrow.up", action: model.airDropStagedFiles)
        Button(L10n.string("Zip"), systemImage: "doc.zipper", action: model.zipStagedFiles)
        Button(L10n.string("Clear"), systemImage: "trash", action: model.clear)
      }
    }
  }

  /// One staged file. Drag it into another app to hand over the original file.
  private struct StagedFileView: View {
    let item: FileShelfItem
    let model: FileShelfModel

    var body: some View {
      VStack(spacing: 2) {
        summary
          .opacity(item.isMissing ? 0.5 : 1)
          .overlay {
            if !item.isMissing {
              FileDragSource(file: item.url)
            }
          }
          .help(item.url.path)
        buttons
      }
      .padding(4)
      .frame(width: 92)
    }

    private var summary: some View {
      VStack(spacing: 2) {
        Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path))
          .resizable()
          .frame(width: 36, height: 36)
          .accessibilityHidden(true)
        Text(item.name)
          .font(.caption)
          .lineLimit(1)
          .truncationMode(.middle)
        Text(item.detail)
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity)
    }

    private var buttons: some View {
      HStack(spacing: 8) {
        if item.isArchive, !item.isMissing {
          Button(L10n.string("Unzip"), systemImage: "arrow.up.bin") { model.unzip(item) }
            .disabled(model.archiveJob != nil)
        }
        if item.isDirectory, !model.isPinned(item) {
          Button(L10n.string("Pin Folder"), systemImage: "pin") { model.pin([item.url]) }
        }
        Button(L10n.string("Remove from Shelf"), systemImage: "xmark") { model.remove(item) }
      }
      .labelStyle(.iconOnly)
      .buttonStyle(.borderless)
      .controlSize(.small)
    }
  }

  private struct PinnedFoldersView: View {
    let model: FileShelfModel

    var body: some View {
      HStack(spacing: 6) {
        Button(
          L10n.string("Pin Folders…"), systemImage: "folder.badge.plus",
          action: model.choosePinnedFolders
        )
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        ScrollView(.horizontal) {
          HStack(spacing: 6) {
            ForEach(model.pinnedFolders) { row(for: $0) }
          }
        }
        .scrollIndicators(.never)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(for folder: FileShelfItem) -> some View {
      HStack(spacing: 2) {
        Button(folder.name, systemImage: folder.isMissing ? "questionmark.folder" : "folder") {
          model.openPinnedFolder(folder)
        }
        .help(folder.url.path)
        Button(L10n.format("Unpin %@", folder.name), systemImage: "xmark") { model.unpin(folder) }
          .labelStyle(.iconOnly)
          .foregroundStyle(.secondary)
      }
      .font(.caption)
      .buttonStyle(.borderless)
    }
  }

  extension FileShelfItem {
    fileprivate var detail: String {
      switch status {
      case .file(let byteCount): byteCount.formatted(.byteCount(style: .file))
      case .directory: L10n.string("Folder")
      case .missing: L10n.string("Missing")
      case nil: " "
      }
    }
  }
#endif
