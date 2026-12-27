#if os(macOS)
  import AppKit
  import SwiftUI

  /// The window that shows the script just below the camera, outside the notch.
  ///
  /// **Screen capture.** The panel is always `sharingType = .none`, whatever the host's "Hide from
  /// screen capture" setting says. The plugin cannot read that setting, and a script that appears
  /// in a shared screen by mistake is worse than a panel that is hidden from a capture the user
  /// wanted. This is best effort, like the host's own setting: apps that honor `sharingType`
  /// do not see the window, but macOS does not guarantee it for every capture tool and
  /// accessibility clients can read the text.
  @MainActor
  final class TeleprompterPanelController: TeleprompterPanelPresenting {
    static let sharingType = NSWindow.SharingType.none

    private static let width: CGFloat = 460
    private static let height: CGFloat = 140
    private static let gap: CGFloat = 4

    private(set) var panel: TeleprompterPanel?
    private var screenObserver: (any NSObjectProtocol)?
    private let ordersFront: Bool

    /// - Parameter ordersFront: Tests build the panel without putting it on the screen.
    init(ordersFront: Bool = true) {
      self.ordersFront = ordersFront
    }

    func show(model: TeleprompterModel) -> Bool {
      guard NSApp != nil, let screen = Self.activeScreen() else { return false }
      let panel = self.panel ?? makePanel(model: model)
      self.panel = panel
      place(panel, on: screen)
      if ordersFront { panel.orderFrontRegardless() }
      registerScreenObserver()
      return true
    }

    /// Takes the panel down with its view, so the model is released and nothing keeps asking for
    /// frames. The view is released one turn later, because this can run from a button inside it.
    func hide() {
      removeScreenObserver()
      guard let panel else { return }
      self.panel = nil
      panel.orderOut(nil)
      Task { @MainActor in
        panel.contentView = nil
        panel.close()
      }
    }

    isolated deinit {
      removeScreenObserver()
      panel?.orderOut(nil)
      panel?.contentView = nil
    }

    private func makePanel(model: TeleprompterModel) -> TeleprompterPanel {
      let panel = TeleprompterPanel()
      let host = NSHostingView(rootView: TeleprompterPanelView(model: model))
      host.sizingOptions = []
      host.safeAreaRegions = []
      panel.contentView = host
      return panel
    }

    private func place(_ panel: TeleprompterPanel, on screen: NSScreen) {
      let frame = Self.frame(on: screen)
      if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    private func registerScreenObserver() {
      guard screenObserver == nil else { return }
      screenObserver = NotificationCenter.default.addObserver(
        forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, let panel = self.panel, let screen = Self.activeScreen() else { return }
          self.place(panel, on: screen)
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
      return NSScreen.screens.first { $0.frame.contains(pointer) }
        ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// Centered, hanging from the bottom of the camera housing (or of the menu bar).
    static func frame(on screen: NSScreen) -> NSRect {
      let topInset = max(screen.safeAreaInsets.top, screen.frame.maxY - screen.visibleFrame.maxY)
      let width = max(160, min(Self.width, screen.frame.width - 48))
      return NSRect(
        x: screen.frame.midX - width / 2,
        y: screen.frame.maxY - topInset - gap - height,
        width: width, height: height)
    }
  }

  /// Borderless, non-activating and never key, so it does not take focus from the app that is
  /// being presented.
  final class TeleprompterPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
      super.init(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
        defer: true)
      level = .floating
      collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
      backgroundColor = .clear
      isOpaque = false
      hasShadow = false
      hidesOnDeactivate = false
      isReleasedWhenClosed = false
      animationBehavior = .none
      appearance = NSAppearance(named: .darkAqua)
      sharingType = TeleprompterPanelController.sharingType
    }

    /// Keeps AppKit from moving the panel below the menu bar on a screen without a notch.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
      frameRect
    }
  }

  private struct TeleprompterPanelView: View {
    let model: TeleprompterModel
    @State private var isHovering = false

    var body: some View {
      TeleprompterScrollSurface(model: model, surface: .panel)
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .background(.black.opacity(0.88), in: .rect(cornerRadius: 14, style: .continuous))
        .overlay(alignment: .topTrailing) { buttons }
        .onHover { isHovering = $0 }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private var buttons: some View {
      if isHovering {
        HStack(spacing: 6) {
          Button(
            model.isPlaying ? "Pause" : "Play",
            systemImage: model.isPlaying ? "pause.fill" : "play.fill",
            action: model.togglePlayback
          )
          Button("Close", systemImage: "xmark", action: model.hidePanel)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.notch)
        .controlSize(.small)
        .padding(6)
      }
    }
  }
#endif
