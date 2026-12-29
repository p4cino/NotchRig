#if os(macOS)
  import AppKit
  import SwiftUI

  /// Manages the floating click-through strip displaying the active lyric line beneath the notch.
  @MainActor
  final class LyricsStripPanelController {
    private static let maxStripWidth: CGFloat = 520
    private static let stripHeight: CGFloat = 34
    private static let topMargin: CGFloat = 6

    private let model: LyricsModel
    private var panel: LyricsStripPanel?
    private var screenObserver: (any NSObjectProtocol)?

    init(model: LyricsModel) {
      self.model = model
    }

    isolated deinit {
      close()
    }

    func update() {
      guard model.shouldShowCompactStrip, model.activeLine != nil else {
        panel?.orderOut(nil)
        removeScreenObserver()
        return
      }
      guard NSApp != nil else { return }
      registerScreenObserverIfNeeded()
      guard let screen = Self.activeScreen() else {
        panel?.orderOut(nil)
        return
      }
      let panel = ensurePanel()
      let targetFrame = Self.stripFrame(on: screen)
      if panel.frame != targetFrame {
        panel.setFrame(targetFrame, display: true)
      }
      panel.orderFrontRegardless()
    }

    func close() {
      removeScreenObserver()
      guard let panel else { return }
      self.panel = nil
      panel.orderOut(nil)
      panel.contentView = nil
      panel.close()
    }

    private func ensurePanel() -> LyricsStripPanel {
      if let panel { return panel }
      let created = LyricsStripPanel()
      let hostingView = NSHostingView(rootView: LyricsStripView(model: model))
      hostingView.sizingOptions = []
      hostingView.safeAreaRegions = []
      created.contentView = hostingView
      panel = created
      return created
    }

    private func registerScreenObserverIfNeeded() {
      guard screenObserver == nil else { return }
      screenObserver = NotificationCenter.default.addObserver(
        forName: NSApplication.didChangeScreenParametersNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.update()
        }
      }
    }

    private func removeScreenObserver() {
      guard let screenObserver else { return }
      NotificationCenter.default.removeObserver(screenObserver)
      self.screenObserver = nil
    }

    private static func activeScreen() -> NSScreen? {
      let pointer = NSEvent.mouseLocation
      if let pointerScreen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) {
        return pointerScreen
      }
      return NSScreen.main ?? NSScreen.screens.first
    }

    private static func stripFrame(on screen: NSScreen) -> NSRect {
      let topInset = max(screen.safeAreaInsets.top, screen.frame.maxY - screen.visibleFrame.maxY)
      let width = max(120, min(maxStripWidth, screen.frame.width - 48))
      let x = screen.frame.midX - width / 2
      let y = screen.frame.maxY - (topInset + topMargin) - stripHeight
      return NSRect(x: x, y: y, width: width, height: stripHeight)
    }
  }

  /// Borderless non-activating panel that floats below the notch without capturing mouse events.
  private final class LyricsStripPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
      super.init(
        contentRect: .zero,
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: true
      )
      level = .floating
      collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
      backgroundColor = .clear
      isOpaque = false
      hasShadow = false
      ignoresMouseEvents = true
      hidesOnDeactivate = false
      // The plugin cannot read the host's capture preference, so stay private by default.
      sharingType = .none
      isReleasedWhenClosed = false
      animationBehavior = .none
      appearance = NSAppearance(named: .darkAqua)
    }

    /// Prevents AppKit from clamping the panel below the menu bar on screens without a notch.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
      frameRect
    }
  }

  private struct LyricsStripView: View {
    let model: LyricsModel

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    /// Reduce Transparency and Increase Contrast turn the glass into nearly opaque black.
    private var glass: LyricsHostGlass {
      reduceTransparency || contrast == .increased ? .accessible : model.glass
    }

    var body: some View {
      Group {
        if let line = model.activeLine {
          HStack(spacing: 8) {
            Image(systemName: "quote.bubble")
              .font(.caption.weight(.semibold))
              .foregroundStyle(.secondary)
            Text(line.text)
              .font(.callout.weight(.medium))
              .foregroundStyle(.primary)
              .lineLimit(1)
              .truncationMode(.tail)
          }
          .padding(.horizontal, 14)
          .frame(height: 30)
          .background { backgroundView }
          .padding(.vertical, 2)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
      .preferredColorScheme(.dark)
    }

    @ViewBuilder private var backgroundView: some View {
      switch model.preferences.surfaceStyle {
      case .liquidGlass:
        ZStack {
          Color.clear
            .glassEffect(.regular.tint(.black.opacity(glass.tintOpacity)), in: .capsule)
          Capsule()
            .fill(
              LinearGradient(
                colors: [
                  .black.opacity(glass.scrimTopOpacity),
                  .black.opacity(glass.scrimBottomOpacity),
                ],
                startPoint: .top,
                endPoint: .bottom
              )
            )
          Capsule()
            .strokeBorder(.white.opacity(glass.edgeOpacity), lineWidth: 1)
        }
      case .classicBlack:
        ZStack {
          Capsule()
            .fill(.black.opacity(0.92))
            .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
          Capsule()
            .strokeBorder(.white.opacity(0.12), lineWidth: 1)
        }
      }
    }
  }
#endif
