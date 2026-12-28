#if os(macOS)
  import AppKit
  import SwiftUI

  /// Floating keyboard-focus search panel modeled on `QuickCalcInputPanel`.
  ///
  /// Closes on Escape, resigning key focus, successful launch/copy, or `stop()`.
  @MainActor
  final class LauncherPanelPresenter: LauncherPresenter {
    private static let width: CGFloat = 520
    private var panel: LauncherPanel?

    func present(model: LauncherModel, hideFromScreenCapture: Bool) {
      dismiss()
      let panel = LauncherPanel(hideFromScreenCapture: hideFromScreenCapture)
      let content = LauncherPanelContentView(
        model: model,
        onClose: { [weak self, weak model] in
          model?.isPresentingAddSnippet = false
          self?.dismiss()
        }
      )
      .frame(width: Self.width)
      .background(.regularMaterial, in: .rect(cornerRadius: 16))

      let hosting = NSHostingView(rootView: content)
      panel.contentView = hosting
      panel.setContentSize(hosting.fittingSize)
      panel.onClose = { [weak self, weak model] in
        model?.isPresentingAddSnippet = false
        self?.dismiss()
      }
      position(panel)
      self.panel = panel
      panel.makeKeyAndOrderFront(nil)
    }

    func dismiss() {
      guard let panel else { return }
      self.panel = nil
      panel.onClose = {}
      panel.contentView = nil
      panel.orderOut(nil)
    }

    private func position(_ panel: NSPanel) {
      let pointer = NSEvent.mouseLocation
      let screen =
        NSScreen.screens.first { $0.frame.contains(pointer) }
        ?? NSScreen.main
        ?? NSScreen.screens.first
      guard let frame = screen?.visibleFrame else { return }
      let size = panel.frame.size
      panel.setFrameOrigin(
        CGPoint(x: frame.midX - size.width / 2, y: frame.maxY - size.height - 96)
      )
    }
  }

  private struct LauncherPanelContentView: View {
    @Bindable var model: LauncherModel
    let onClose: () -> Void

    @FocusState private var isSearchFocused: Bool
    @State private var snippetTitle = ""
    @State private var snippetKeyword = ""
    @State private var snippetBody = ""

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        if model.isPresentingAddSnippet {
          addSnippetForm
        } else {
          searchContent
        }
      }
      .padding(14)
      .onAppear {
        if !model.isPresentingAddSnippet {
          isSearchFocused = true
        }
      }
      .onChange(of: model.isPresentingAddSnippet) {
        if !model.isPresentingAddSnippet {
          isSearchFocused = true
        }
      }
    }

    private var searchContent: some View {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 8) {
          Image(systemName: "magnifyingglass")
            .foregroundStyle(.secondary)
          TextField("Search apps, files, settings, or snippets…", text: $model.query)
            .textFieldStyle(.plain)
            .font(.title3)
            .focused($isSearchFocused)
            .onSubmit {
              _ = model.activateSelected(dismissAfter: true)
            }
            .onKeyPress(.upArrow) {
              model.moveSelection(by: -1)
              return .handled
            }
            .onKeyPress(.downArrow) {
              model.moveSelection(by: 1)
              return .handled
            }
            .onKeyPress(.escape) {
              onClose()
              return .handled
            }
          if model.isLoadingApplications || model.fileSearchStatus == .searching {
            ProgressView().controlSize(.small)
          }
          if !model.query.isEmpty {
            Button("Clear", systemImage: "xmark.circle.fill") {
              model.query = ""
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
          }
        }

        Divider()

        if model.results.isEmpty {
          Text(emptyStateText)
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 60)
        } else {
          ScrollViewReader { proxy in
            ScrollView(.vertical) {
              LazyVStack(spacing: 2) {
                ForEach(Array(model.results.enumerated()), id: \.element.id) { index, item in
                  LauncherPanelRow(
                    item: item,
                    isSelected: index == model.selectedIndex
                  ) {
                    model.select(index: index)
                    _ = model.activate(item, dismissAfter: true)
                  }
                  .id(item.id)
                }
              }
            }
            .frame(maxHeight: 280)
            .onChange(of: model.selectedIndex) {
              if let item = model.selectedItem {
                proxy.scrollTo(item.id)
              }
            }
          }
        }

        Divider()

        HStack(spacing: 8) {
          Text(footerText)
            .font(.caption2)
            .foregroundStyle(isFooterError ? .orange : .secondary)
            .lineLimit(1)
          Spacer(minLength: 8)
          Button("Add Snippet") {
            model.isPresentingAddSnippet = true
          }
          .controlSize(.small)
          Text("↑↓ Navigate  ·  ↵ Open/Copy  ·  ⎋ Close")
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
      }
    }

    private var addSnippetForm: some View {
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Label("Add Snippet", systemImage: "text.badge.plus")
            .font(.headline)
          Spacer()
          Button("Back") {
            model.isPresentingAddSnippet = false
          }
          .controlSize(.small)
        }

        TextField("Title", text: $snippetTitle)
          .textFieldStyle(.roundedBorder)
        TextField("Optional keyword (e.g. ;sig)", text: $snippetKeyword)
          .textFieldStyle(.roundedBorder)
        TextField("Snippet text", text: $snippetBody, axis: .vertical)
          .textFieldStyle(.roundedBorder)
          .lineLimit(3...6)

        if let error = model.snippetError {
          Text(error)
            .font(.caption)
            .foregroundStyle(.orange)
        }

        HStack {
          Spacer()
          Button("Cancel") {
            model.isPresentingAddSnippet = false
            onClose()
          }
          Button("Save Snippet") {
            let draft = LauncherSnippetDraft(
              title: snippetTitle,
              keyword: snippetKeyword,
              body: snippetBody
            )
            if model.addSnippet(draft) {
              snippetTitle = ""
              snippetKeyword = ""
              snippetBody = ""
            }
          }
          .keyboardShortcut(.defaultAction)
        }
      }
    }

    private var emptyStateText: String {
      if let message = model.fileSearchStatus.message { return message }
      if !model.query.isEmpty {
        return "No matching apps, snippets, settings, or readable files."
      }
      return "Start typing to search apps, snippets, System Settings, and local files."
    }

    private var footerText: String {
      if let message = model.fileSearchStatus.message { return message }
      if let status = model.statusMessage { return status }
      return LauncherFileSearchScope.shortHint
    }

    private var isFooterError: Bool {
      model.fileSearchStatus.message != nil
    }
  }

  private struct LauncherPanelRow: View {
    let item: LauncherItem
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
      Button(action: action) {
        HStack(spacing: 8) {
          Image(systemName: item.systemImage)
            .frame(width: 18)
            .foregroundStyle(isSelected ? .primary : .secondary)
          VStack(alignment: .leading, spacing: 1) {
            Text(item.title)
              .font(.callout.weight(.medium))
              .lineLimit(1)
            Text(item.subtitle)
              .font(.caption2)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
          Spacer(minLength: 8)
          Text(item.kind.displayLabel)
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
          isSelected ? Color.accentColor.opacity(0.24) : Color.clear,
          in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
    }
  }

  private final class LauncherPanel: NSPanel {
    var onClose: () -> Void = {}

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(hideFromScreenCapture: Bool) {
      super.init(
        contentRect: .zero,
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: true
      )
      level = .floating
      collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
      backgroundColor = .clear
      isOpaque = false
      hasShadow = true
      sharingType = hideFromScreenCapture ? .none : .readOnly
      hidesOnDeactivate = false
      isReleasedWhenClosed = false
      animationBehavior = .none
    }

    override func cancelOperation(_ sender: Any?) {
      onClose()
    }

    override func resignKey() {
      super.resignKey()
      onClose()
    }
  }
#endif
