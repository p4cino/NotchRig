#if os(macOS)
  import AppKit

  /// Shows a transparent, dimmed overlay on every display and lets the user drag one rectangle.
  /// Escape or ``dismiss()`` closes it without a result; the first completed drag wins.
  @MainActor
  final class MacScreenOCRRegionSelector: ScreenOCRRegionSelector {
    private var panels: [ScreenOCROverlayPanel] = []
    private var continuation: CheckedContinuation<ScreenOCRSelection?, Never>?
    private var session = 0

    func selectRegion(hidesFromScreenCapture: Bool) async -> ScreenOCRSelection? {
      guard continuation == nil, !Task.isCancelled else { return nil }
      session += 1
      let current = session
      return await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
          let panels = makePanels(hidesFromScreenCapture: hidesFromScreenCapture)
          guard !panels.isEmpty else {
            continuation.resume(returning: nil)
            return
          }
          self.continuation = continuation
          self.panels = panels
          for panel in panels {
            panel.orderFrontRegardless()
          }
          panels.first?.makeKeyAndOrderFront(nil)
        }
      } onCancel: {
        Task { @MainActor [weak self] in
          self?.dismiss(session: current)
        }
      }
    }

    func dismiss() {
      finish(with: nil)
    }

    private func dismiss(session expected: Int) {
      guard session == expected else { return }
      finish(with: nil)
    }

    private func makePanels(hidesFromScreenCapture: Bool) -> [ScreenOCROverlayPanel] {
      NSScreen.screens.compactMap { screen in
        guard
          let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
            as? NSNumber
        else { return nil }
        let display = ScreenOCRDisplay(
          id: number.uint32Value, width: screen.frame.width, height: screen.frame.height,
          scale: screen.backingScaleFactor)
        let panel = ScreenOCROverlayPanel(
          screen: screen, display: display, hidesFromScreenCapture: hidesFromScreenCapture)
        panel.overlayView.onSelect = { [weak self] selection in
          self?.finish(with: selection)
        }
        panel.overlayView.onCancel = { [weak self] in
          self?.finish(with: nil)
        }
        return panel
      }
    }

    private func finish(with selection: ScreenOCRSelection?) {
      guard let continuation else { return }
      self.continuation = nil
      let windowIDs = panels.map { UInt32(truncatingIfNeeded: $0.windowNumber) }
      var selection = selection
      selection?.excludedWindowIDs = windowIDs
      let closing = panels
      panels = []
      for panel in closing {
        panel.overlayView.onSelect = { _ in }
        panel.overlayView.onCancel = {}
        panel.orderOut(nil)
      }
      // The drag that ended may still be inside the view's event handler, so the windows are
      // closed one turn later; they are already off the screen.
      Task { @MainActor in
        for panel in closing {
          panel.close()
        }
      }
      continuation.resume(returning: selection)
    }
  }

  private final class ScreenOCROverlayPanel: NSPanel {
    let overlayView: ScreenOCROverlayView

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(screen: NSScreen, display: ScreenOCRDisplay, hidesFromScreenCapture: Bool) {
      overlayView = ScreenOCROverlayView(display: display)
      super.init(
        contentRect: screen.frame,
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: false
      )
      level = .screenSaver
      collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
      backgroundColor = .clear
      isOpaque = false
      hasShadow = false
      hidesOnDeactivate = false
      isReleasedWhenClosed = false
      animationBehavior = .none
      sharingType = hidesFromScreenCapture ? .none : .readOnly
      contentView = overlayView
      setFrame(screen.frame, display: false)
      setAccessibilityLabel("Select an area of the screen to recognize text")
    }

    override func cancelOperation(_ sender: Any?) {
      overlayView.onCancel()
    }
  }

  private final class ScreenOCROverlayView: NSView {
    private static let dimColor = NSColor.black.withAlphaComponent(0.3)
    private static let hitColor = NSColor.white.withAlphaComponent(0.01)

    private let display: ScreenOCRDisplay
    private var dragStart: NSPoint?
    private var dragEnd: NSPoint?

    var onSelect: (ScreenOCRSelection) -> Void = { _ in }
    var onCancel: () -> Void = {}

    // Top-left origin: view coordinates are then ScreenCaptureKit's display coordinates.
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(display: ScreenOCRDisplay) {
      self.display = display
      super.init(frame: NSRect(x: 0, y: 0, width: display.width, height: display.height))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
      addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseDown(with event: NSEvent) {
      window?.makeFirstResponder(self)
      dragStart = convert(event.locationInWindow, from: nil)
      dragEnd = dragStart
      needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
      guard dragStart != nil else { return }
      dragEnd = convert(event.locationInWindow, from: nil)
      needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
      guard let start = dragStart else { return }
      let end = convert(event.locationInWindow, from: nil)
      dragStart = nil
      dragEnd = nil
      needsDisplay = true
      let result = ScreenOCRGeometry.selection(
        dragFrom: ScreenOCRPoint(x: start.x, y: start.y),
        to: ScreenOCRPoint(x: end.x, y: end.y),
        on: display)
      // A click or a twitch is too small: keep the overlay so the user can drag again.
      if case .success(let selection) = result {
        onSelect(selection)
      }
    }

    override func rightMouseDown(with event: NSEvent) {
      onCancel()
    }

    override func keyDown(with event: NSEvent) {
      if event.keyCode == 53 {
        onCancel()
      } else {
        super.keyDown(with: event)
      }
    }

    override func draw(_ dirtyRect: NSRect) {
      Self.dimColor.setFill()
      bounds.fill()
      guard let start = dragStart, let end = dragEnd else { return }
      let spanned = ScreenOCRGeometry.normalizedRect(
        from: ScreenOCRPoint(x: start.x, y: start.y), to: ScreenOCRPoint(x: end.x, y: end.y),
        width: display.width, height: display.height)
      let rect = NSRect(x: spanned.x, y: spanned.y, width: spanned.width, height: spanned.height)
      // Punch the selection out of the dim layer, keeping a nearly invisible fill so that the
      // window server still delivers the drag to this window.
      Self.hitColor.setFill()
      rect.fill(using: .copy)
      NSColor.white.setStroke()
      let outline = NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5))
      outline.lineWidth = 1
      outline.stroke()
      drawSizeLabel(for: rect)
    }

    private func drawSizeLabel(for rect: NSRect) {
      let text = "\(Int(rect.width)) × \(Int(rect.height))" as NSString
      let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
        .foregroundColor: NSColor.white,
      ]
      let size = text.size(withAttributes: attributes)
      let padding = 4.0
      var origin = NSPoint(x: rect.minX, y: rect.maxY + 6)
      if origin.y + size.height + padding * 2 > bounds.maxY {
        origin.y = rect.minY - size.height - padding * 2 - 6
      }
      let background = NSRect(
        x: origin.x, y: origin.y, width: size.width + padding * 2, height: size.height + padding * 2
      )
      NSColor.black.withAlphaComponent(0.7).setFill()
      NSBezierPath(roundedRect: background, xRadius: 4, yRadius: 4).fill()
      text.draw(
        at: NSPoint(x: origin.x + padding, y: origin.y + padding), withAttributes: attributes)
    }
  }
#endif
