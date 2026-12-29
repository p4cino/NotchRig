#if os(macOS)
  import AppKit
  import NotchPluginSDK
  import SwiftUI

  struct ClipboardOCRView: View {
    private static let filters: [ClipboardFilter] = [.all, .text, .links, .images, .pinned]

    @Bindable var model: ClipboardOCRModel
    @State private var isSearchPresented = false
    @FocusState private var isSearchFocused: Bool

    var body: some View {
      VStack(spacing: 6) {
        toolbar
        if model.configuration.isCapturePaused {
          pauseBanner
        }
        if let notice = model.notice {
          noticeBar(notice)
        }
        content
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      .onAppear { model.checkPasteboardNow() }
    }

    private var toolbar: some View {
      HStack(spacing: 6) {
        HStack(spacing: 4) {
          ForEach(Self.filters, id: \.self) { filter in
            filterPill(filter)
          }
        }
        Spacer(minLength: 4)
        searchControl
        ocrControl
        screenOCRControl
        Button(L10n.string("Clear"), systemImage: "trash", action: model.clearHistory)
          .labelStyle(.iconOnly)
          .controlSize(.small)
          .buttonStyle(.notch)
          .disabled(model.items.isEmpty)
          .help(L10n.string("Clear History"))
      }
    }

    private func filterPill(_ filter: ClipboardFilter) -> some View {
      let isSelected = model.filter == filter
      return Button {
        model.filter = filter
      } label: {
        Text(filter.title)
          .font(.caption.weight(isSelected ? .semibold : .medium))
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
          .foregroundStyle(isSelected ? .primary : .secondary)
          .padding(.horizontal, 8)
          .frame(height: 20)
          .background {
            Capsule()
              .fill(.white.opacity(isSelected ? 0.18 : 0.05))
            if isSelected {
              Capsule()
                .strokeBorder(.white.opacity(0.18))
            }
          }
      }
      .buttonStyle(.borderless)
      .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var searchControl: some View {
      HStack(spacing: 4) {
        if !model.searchQuery.isEmpty {
          Button {
            isSearchPresented = true
          } label: {
            HStack(spacing: 3) {
              Image(systemName: "magnifyingglass")
              Text(model.searchQuery)
                .lineLimit(1)
                .frame(maxWidth: 72)
            }
            .font(.caption2.weight(.medium))
          }
          .controlSize(.small)
          .buttonStyle(.notch)
          .help(L10n.string("Edit Search"))

          Button(L10n.string("Clear Search"), systemImage: "xmark.circle.fill") {
            model.searchQuery = ""
          }
          .labelStyle(.iconOnly)
          .buttonStyle(.borderless)
          .controlSize(.small)
          .foregroundStyle(.secondary)
          .help(L10n.string("Clear Search"))
        } else {
          Button(L10n.string("Search"), systemImage: "magnifyingglass") {
            isSearchPresented = true
          }
          .labelStyle(.iconOnly)
          .controlSize(.small)
          .buttonStyle(.notch)
          .help(L10n.string("Search History & OCR"))
        }
      }
      .popover(isPresented: $isSearchPresented, arrowEdge: .bottom) {
        searchPopover
      }
    }

    private var searchPopover: some View {
      HStack(spacing: 6) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(.secondary)
        TextField(L10n.string("Search history & OCR…"), text: $model.searchQuery)
          .textFieldStyle(.plain)
          .focused($isSearchFocused)
          .onSubmit { isSearchPresented = false }
        if !model.searchQuery.isEmpty {
          Button(L10n.string("Clear Search"), systemImage: "xmark.circle.fill") {
            model.searchQuery = ""
          }
          .labelStyle(.iconOnly)
          .buttonStyle(.borderless)
          .foregroundStyle(.secondary)
        }
      }
      .padding(10)
      .frame(width: 240)
      .onAppear { isSearchFocused = true }
    }

    private var screenOCRControl: some View {
      Button(
        L10n.string("Recognize Text from Screen"), systemImage: "viewfinder.rectangular",
        action: model.screenOCR.recognizeFromScreen
      )
      .labelStyle(.iconOnly)
      .controlSize(.small)
      .buttonStyle(.notch)
      .disabled(model.screenOCR.state.isBusy)
      .help(L10n.string("Recognize Text from Screen"))
    }

    @ViewBuilder private var ocrControl: some View {
      if model.isRunningOCR {
        HStack(spacing: 4) {
          ProgressView()
            .controlSize(.small)
          Button(L10n.string("Cancel OCR"), systemImage: "xmark", action: model.cancelOCR)
            .labelStyle(.iconOnly)
            .controlSize(.small)
            .buttonStyle(.notch)
            .help(L10n.string("Cancel OCR"))
        }
      } else {
        Button(
          L10n.string("Scan Image"), systemImage: "text.viewfinder",
          action: model.ocrImageFilePicker
        )
        .labelStyle(.iconOnly)
        .controlSize(.small)
        .buttonStyle(.notch)
        .help(L10n.string("Scan Image with OCR"))
      }
    }

    private var pauseBanner: some View {
      HStack(spacing: 8) {
        Label(L10n.string("Capture paused"), systemImage: "pause.circle.fill")
          .font(.caption)
          .foregroundStyle(.secondary)
        Spacer(minLength: 8)
        Button(L10n.string("Resume"), action: model.toggleCapturePaused)
          .controlSize(.small)
          .buttonStyle(.notchProminent)
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 4)
      .background(
        .white.opacity(0.06),
        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
      )
    }

    private func noticeBar(_ notice: String) -> some View {
      HStack(spacing: 6) {
        Label(notice, systemImage: "info.circle")
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.tail)
        Spacer(minLength: 4)
        Button(L10n.string("Dismiss"), systemImage: "xmark", action: model.dismissNotice)
          .labelStyle(.iconOnly)
          .buttonStyle(.borderless)
          .controlSize(.small)
          .foregroundStyle(.secondary)
          .help(L10n.string("Dismiss"))
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 2)
      .help(notice)
    }

    @ViewBuilder private var content: some View {
      let filtered = model.filteredItems
      if model.screenOCR.state != .idle {
        ScreenOCRPanelView(screenOCR: model.screenOCR)
      } else if filtered.isEmpty {
        emptyState
      } else {
        ScrollView {
          LazyVStack(spacing: 4) {
            ForEach(filtered) { item in
              ClipboardRowView(item: item, model: model)
            }
          }
          .padding(.vertical, 1)
        }
        .scrollIndicators(.hidden)
      }
    }

    private var emptyState: some View {
      VStack(spacing: 4) {
        Image(systemName: model.items.isEmpty ? "clipboard" : "magnifyingglass")
          .font(.title3)
          .foregroundStyle(.tertiary)
        Text(
          model.items.isEmpty
            ? L10n.string("Clipboard is empty") : L10n.string("No matching entries")
        )
        .font(.callout.weight(.medium))
        .foregroundStyle(.secondary)
        Text(L10n.string("Copy text, links, or images — or drop an image here for OCR."))
          .font(.caption2)
          .foregroundStyle(.tertiary)
          .lineLimit(1)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private struct ClipboardRowView: View {
    let item: ClipboardItem
    let model: ClipboardOCRModel

    @State private var isHovered = false

    var body: some View {
      HStack(spacing: 8) {
        Button {
          model.copyToPasteboard(item)
        } label: {
          HStack(spacing: 8) {
            leadingVisual
            VStack(alignment: .leading, spacing: 1) {
              Text(item.previewText)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
              subtitleRow
            }
            Spacer(minLength: 4)
          }
          .contentShape(.rect)
        }
        .buttonStyle(.plain)

        trailingActions
      }
      .padding(.horizontal, 8)
      .frame(height: 38)
      .background(
        .white.opacity(isHovered ? 0.09 : 0.04),
        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
      )
      .onHover { isHovered = $0 }
    }

    @ViewBuilder private var leadingVisual: some View {
      switch item.content {
      case .image(let info):
        ClipboardThumbnailView(data: info.thumbnailPNG)
      case .link:
        iconTile("link")
      case .text:
        iconTile("doc.text")
      }
    }

    private func iconTile(_ systemName: String) -> some View {
      Image(systemName: systemName)
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(width: 28, height: 28)
        .background(
          .white.opacity(0.06),
          in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
    }

    private var subtitleRow: some View {
      HStack(spacing: 5) {
        if case .image(let info) = item.content {
          Text("\(info.width)×\(info.height)")
          if let ocrText = info.ocrText, !ocrText.isEmpty {
            Text("OCR")
              .font(.caption2.weight(.semibold))
              .padding(.horizontal, 4)
              .background(.white.opacity(0.14), in: Capsule())
          }
        } else if case .link(let url) = item.content {
          Text(url.host(percentEncoded: false) ?? url.absoluteString)
            .lineLimit(1)
            .truncationMode(.middle)
        }
        if let appName = sourceAppName {
          Text(appName)
            .lineLimit(1)
        }
        Text(
          item.capturedAt.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated))
        )
        .lineLimit(1)
      }
      .font(.caption2)
      .foregroundStyle(.tertiary)
    }

    private var trailingActions: some View {
      HStack(spacing: 6) {
        Button(L10n.string("Copy"), systemImage: "doc.on.doc") {
          model.copyToPasteboard(item)
        }
        .help(L10n.string("Copy"))

        if case .link(let url) = item.content {
          Button(L10n.string("Open Link"), systemImage: "arrow.up.right.square") {
            model.openLink(url)
          }
          .help(L10n.string("Open Link"))
        }

        if item.isImage {
          Button(L10n.string("Run OCR"), systemImage: "text.viewfinder") {
            model.ocrItem(item)
          }
          .disabled(model.isRunningOCR)
          .help(L10n.string("Extract Text with OCR"))
        }

        Button(
          item.isPinned ? L10n.string("Unpin") : L10n.string("Pin"),
          systemImage: item.isPinned ? "pin.fill" : "pin"
        ) {
          model.togglePin(item)
        }
        .foregroundStyle(item.isPinned ? .primary : .secondary)
        .help(item.isPinned ? L10n.string("Unpin") : L10n.string("Pin"))

        Button(L10n.string("Delete"), systemImage: "trash") {
          model.delete(item)
        }
        .help(L10n.string("Delete"))
      }
      .labelStyle(.iconOnly)
      .buttonStyle(.borderless)
      .controlSize(.small)
      .foregroundStyle(.secondary)
    }

    private var sourceAppName: String? {
      guard let bundleID = item.sourceAppBundleID, !bundleID.isEmpty else { return nil }
      return bundleID.split(separator: ".").last.map(String.init)
    }
  }

  private struct ClipboardThumbnailView: View, Equatable {
    let data: Data

    var body: some View {
      Group {
        if let nsImage = NSImage(data: data) {
          Image(nsImage: nsImage)
            .resizable()
            .aspectRatio(contentMode: .fill)
        } else {
          Image(systemName: "photo")
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.white.opacity(0.06))
        }
      }
      .frame(width: 28, height: 28)
      .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
      .accessibilityLabel(L10n.string("Clipboard image thumbnail"))
    }
  }
#endif
