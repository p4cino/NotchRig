#if os(macOS)
  import AppKit
  import SwiftUI

  /// Keeps the notch panel in sync with the core state and the connected displays.
  ///
  /// Entirely event-driven: it does no work while nothing changes.
  @MainActor
  public final class NotchWindowController: NSObject {
    private static let animationDuration: TimeInterval = 0.22

    private let hub: NotchHub
    private let panel = NotchPanel()
    private let surface: NotchSurfaceView
    private var presentationObserver: PresentationObserver?
    private var clickMonitor: Any?

    public init(hub: NotchHub) {
      self.hub = hub
      let content = NSHostingView(rootView: NotchHostView(hub: hub))
      content.sizingOptions = []
      surface = NotchSurfaceView(content: content)
      super.init()
      panel.contentView = surface
      panel.onCancel = { [host = hub.host] in
        if host.mode == .commandPalette {
          host.collapse()
        }
      }
      surface.onPointerEntered = { [host = hub.host] in host.expand() }
      surface.onPointerExited = { [host = hub.host] in host.pointerExited() }
      surface.onSwipe = { [hub] direction in
        guard hub.host.mode == .expanded else { return }
        hub.selectPlugin(offsetBy: direction == .left ? 1 : -1)
      }
      surface.onFileDragEntered = { [hub] in hub.fileDragEntered() }
      surface.onFileDragExited = { [host = hub.host] in host.pointerExited() }
      surface.onFilesDropped = { [hub] in hub.receiveDroppedFiles($0) }
    }

    public func openCommandPalette() {
      environmentDidChange()
      hub.host.openCommandPalette()
    }

    public func show() {
      guard presentationObserver == nil else { return }
      observeEnvironment()
      environmentDidChange()
      presentationObserver = PresentationObserver(hub: hub) { [weak self] in
        self?.apply($0)
      }
    }

    public func close() {
      presentationObserver = nil
      NotificationCenter.default.removeObserver(self)
      NSWorkspace.shared.notificationCenter.removeObserver(self)
      if let clickMonitor {
        NSEvent.removeMonitor(clickMonitor)
      }
      clickMonitor = nil
      panel.orderOut(nil)
    }

    // MARK: Environment

    private func observeEnvironment() {
      let center = NotificationCenter.default
      center.addObserver(
        self, selector: #selector(environmentDidChange),
        name: NSApplication.didChangeScreenParametersNotification, object: nil)
      center.addObserver(
        self, selector: #selector(panelDidResignKey),
        name: NSWindow.didResignKeyNotification, object: panel)

      let workspaceCenter = NSWorkspace.shared.notificationCenter
      for name in [
        NSWorkspace.didActivateApplicationNotification,
        NSWorkspace.activeSpaceDidChangeNotification,
      ] {
        workspaceCenter.addObserver(
          self, selector: #selector(environmentDidChange), name: name, object: nil)
      }

      // A click is the cheapest signal that the user moved to another display. Unlike keyboard
      // monitors, global mouse monitors need no Accessibility permission.
      clickMonitor = NSEvent.addGlobalMonitorForEvents(
        matching: [.leftMouseDown, .rightMouseDown]
      ) { [weak self] _ in
        self?.handleExternalClick()
      }
    }

    private func handleExternalClick() {
      if hub.host.mode != .compact {
        hub.host.collapse()
      }
      environmentDidChange()
    }

    @objc private func environmentDidChange() {
      hub.host.displays = NSScreen.screens.compactMap(\.displayMetrics)
      hub.host.pointer = NSEvent.mouseLocation
      hub.activities.inferredContext = SmartContextResolver.context(
        forBundleIdentifier: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    }

    @objc private func panelDidResignKey() {
      if hub.host.mode == .commandPalette {
        hub.host.collapse()
      }
    }

    // MARK: Presentation

    private func apply(_ presentation: NotchPresentation?) {
      guard let presentation else {
        panel.acceptsKeyboard = false
        panel.orderOut(nil)
        return
      }
      // Release keyboard focus before resizing so ordering out neither interrupts a frame
      // animation nor triggers a spurious mouseEntered from the larger Command Palette bounds.
      if !presentation.acceptsKeyboard, panel.isKeyWindow {
        panel.acceptsKeyboard = false
        panel.orderOut(nil)
      }
      surface.apply(presentation)
      panel.sharingType = presentation.isHiddenFromScreenCapture ? .none : .readOnly
      move(to: presentation.frame)
      updateKeyboardFocus(presentation.acceptsKeyboard)
    }

    private func move(to frame: CGRect) {
      guard panel.frame != frame else { return }
      let isOnSameDisplay = panel.isVisible && panel.frame.intersects(frame)
      let animates =
        isOnSameDisplay && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      guard animates else {
        panel.setFrame(frame, display: true)
        return
      }
      NSAnimationContext.runAnimationGroup { context in
        context.duration = Self.animationDuration
        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
        panel.animator().setFrame(frame, display: true)
      }
    }

    private func updateKeyboardFocus(_ acceptsKeyboard: Bool) {
      panel.acceptsKeyboard = acceptsKeyboard
      if acceptsKeyboard {
        panel.makeKeyAndOrderFront(nil)
      } else {
        panel.orderFrontRegardless()
      }
    }
  }
#endif
