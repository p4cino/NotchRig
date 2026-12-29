#if os(macOS)
  import AppKit
  import NotchPluginSDK
  import Observation
  import SwiftUI

  /// Manages the resizable, optionally always-on-top pop-out lyrics window.
  @MainActor
  final class LyricsPopOutWindowController: NSObject, NSWindowDelegate {
    private static let initialSize = CGSize(width: 380, height: 500)
    private static let minimumSize = CGSize(width: 280, height: 300)

    private let model: LyricsModel
    private let state = PopOutState()
    private var panel: NSPanel?
    private var isClosingProgrammatically = false

    init(model: LyricsModel) {
      self.model = model
      super.init()
    }

    isolated deinit {
      close()
    }

    func setVisible(_ isVisible: Bool) {
      if isVisible {
        guard NSApp != nil else { return }
        let panel = ensurePanel()
        panel.level = state.isPinned ? .floating : .normal
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
      } else {
        panel?.orderOut(nil)
      }
    }

    func close() {
      guard let panel else { return }
      isClosingProgrammatically = true
      self.panel = nil
      panel.delegate = nil
      panel.orderOut(nil)
      panel.contentView = nil
      panel.close()
      isClosingProgrammatically = false
    }

    func windowWillClose(_ notification: Notification) {
      guard !isClosingProgrammatically else { return }
      model.handlePopOutClosed()
    }

    private func ensurePanel() -> NSPanel {
      if let panel { return panel }
      let created = NSPanel(
        contentRect: NSRect(origin: .zero, size: Self.initialSize),
        styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
        backing: .buffered,
        defer: true
      )
      created.title = L10n.string("Lyrics")
      created.titlebarAppearsTransparent = true
      created.appearance = NSAppearance(named: .darkAqua)
      created.backgroundColor = .clear
      created.isOpaque = false
      created.isReleasedWhenClosed = false
      // An accessory app is never frontmost for long; without this the panel would vanish
      // whenever another app is activated.
      created.hidesOnDeactivate = false
      // The plugin cannot read the host's capture preference, so stay private by default.
      created.sharingType = .none
      created.minSize = Self.minimumSize
      created.level = state.isPinned ? .floating : .normal
      created.delegate = self
      let hostingView = NSHostingView(
        rootView: LyricsPopOutView(model: model, state: state) { [weak self] in
          self?.togglePin()
        }
      )
      hostingView.sizingOptions = []
      created.contentView = hostingView
      created.center()
      panel = created
      return created
    }

    private func togglePin() {
      state.isPinned.toggle()
      panel?.level = state.isPinned ? .floating : .normal
    }
  }

  @Observable
  @MainActor
  private final class PopOutState {
    var isPinned = false
  }

  private struct LyricsPopOutView: View {
    let model: LyricsModel
    let state: PopOutState
    let onTogglePin: () -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    /// Reduce Transparency and Increase Contrast turn the glass into nearly opaque black.
    private var glass: LyricsHostGlass {
      reduceTransparency || contrast == .increased ? .accessible : model.glass
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 12) {
        LyricsHeaderView(query: model.activeQuery) {
          Button(L10n.string("Refresh Lyrics"), systemImage: "arrow.clockwise") {
            model.refresh()
          }
          .disabled(model.activeQuery == nil || model.loadState == .loading)
          .help(L10n.string("Refresh Lyrics"))

          Button(
            state.isPinned ? L10n.string("Unpin Window") : L10n.string("Keep Window on Top"),
            systemImage: state.isPinned ? "pin.fill" : "pin"
          ) {
            onTogglePin()
          }
          .help(
            state.isPinned ? L10n.string("Unpin Window") : L10n.string("Keep Window on Top"))
        }

        LyricsContentBody(model: model)
          .frame(maxWidth: .infinity, maxHeight: .infinity)

        Text(L10n.string("Lyrics from LRCLIB (HTTPS)"))
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
      .padding(16)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background {
        backgroundView
          .ignoresSafeArea()
      }
      .preferredColorScheme(.dark)
    }

    @ViewBuilder private var backgroundView: some View {
      switch model.preferences.surfaceStyle {
      case .liquidGlass:
        ZStack {
          Color.clear
            .glassEffect(.regular.tint(.black.opacity(glass.tintOpacity)), in: Rectangle())
          LinearGradient(
            colors: [
              .black.opacity(glass.scrimTopOpacity),
              .black.opacity(glass.scrimBottomOpacity),
            ],
            startPoint: .top,
            endPoint: .bottom
          )
        }
      case .classicBlack:
        Color.black
      }
    }
  }
#endif
