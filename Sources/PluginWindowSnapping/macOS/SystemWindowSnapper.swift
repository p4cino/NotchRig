#if os(macOS)
  import AppKit
  import ApplicationServices
  import Foundation

  struct SystemWindowSnapPermissionClient: WindowSnapPermissionClient {
    func isTrusted() -> Bool {
      AXIsProcessTrusted()
    }

    func requestAccess() -> Bool {
      let promptKey = "AXTrustedCheckOptionPrompt" as CFString
      let options = [promptKey: kCFBooleanTrue as Any] as CFDictionary
      return AXIsProcessTrustedWithOptions(options)
    }
  }

  /// macOS `AXUIElement` window snapper.
  struct SystemWindowSnapper: WindowSnapper {
    func displays() -> [SnapDisplay] {
      let screens = NSScreen.screens
      return screens.enumerated().map { index, screen in
        let displayID =
          (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
          .stringValue ?? "display-\(index)"
        let frame = SnapRect(
          x: screen.frame.origin.x,
          y: screen.frame.origin.y,
          width: screen.frame.size.width,
          height: screen.frame.size.height
        )
        let visibleFrame = SnapRect(
          x: screen.visibleFrame.origin.x,
          y: screen.visibleFrame.origin.y,
          width: screen.visibleFrame.size.width,
          height: screen.visibleFrame.size.height
        )
        // macOS Accessibility origin (0, 0) is the top-left of the screen whose AppKit
        // frame.origin == (0, 0) — NOT NSScreen.main.
        let isPrimary = screen.frame.origin == .zero
        return SnapDisplay(
          id: displayID,
          frame: frame,
          visibleFrame: visibleFrame,
          isPrimary: isPrimary
        )
      }
    }

    func focusedWindowFrame() -> Result<SnapRect, WindowSnapError> {
      let window: AXUIElement
      switch focusedWindowElement() {
      case .success(let element): window = element
      case .failure(let error): return .failure(error)
      }
      if let error = validateWindowState(window) {
        return .failure(error)
      }
      guard let frame = readFrame(of: window) else {
        return .failure(.noFocusedWindow)
      }
      return .success(frame)
    }

    func setFocusedWindowFrame(_ frame: SnapRect) -> Result<Void, WindowSnapError> {
      let window: AXUIElement
      switch focusedWindowElement() {
      case .success(let element): window = element
      case .failure(let error): return .failure(error)
      }

      if let error = validateWindowState(window) {
        return .failure(error)
      }

      var positionSettable: DarwinBoolean = false
      var sizeSettable: DarwinBoolean = false
      AXUIElementIsAttributeSettable(window, kAXPositionAttribute as CFString, &positionSettable)
      AXUIElementIsAttributeSettable(window, kAXSizeAttribute as CFString, &sizeSettable)
      guard positionSettable.boolValue && sizeSettable.boolValue else {
        return .failure(.windowNotResizable)
      }

      var origin = CGPoint(x: frame.x, y: frame.y)
      var size = CGSize(width: frame.width, height: frame.height)
      guard
        let posValue = AXValueCreate(.cgPoint, &origin),
        let sizeValue = AXValueCreate(.cgSize, &size)
      else {
        return .failure(.accessibilityWriteFailed)
      }

      // Position -> Size -> Position handles macOS cross-display clamping quirks.
      let pos1 = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posValue)
      let sizeResult = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue)
      let pos2 = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posValue)

      guard pos1 == .success || pos2 == .success, sizeResult == .success else {
        return .failure(.accessibilityWriteFailed)
      }
      return .success(())
    }

    private func focusedWindowElement() -> Result<AXUIElement, WindowSnapError> {
      guard let app = NSWorkspace.shared.frontmostApplication else {
        return .failure(.noFocusedWindow)
      }
      if app.processIdentifier == NSRunningApplication.current.processIdentifier {
        return .failure(.selfWindowSkipped)
      }
      let appElement = AXUIElementCreateApplication(app.processIdentifier)
      var value: CFTypeRef?
      let status = AXUIElementCopyAttributeValue(
        appElement,
        kAXFocusedWindowAttribute as CFString,
        &value
      )
      guard status == .success, let value else {
        return .failure(.noFocusedWindow)
      }
      // CoreFoundation toll-free/typed AXUIElement check.
      guard CFGetTypeID(value) == AXUIElementGetTypeID() else {
        return .failure(.noFocusedWindow)
      }
      return .success(value as! AXUIElement)
    }

    private func validateWindowState(_ window: AXUIElement) -> WindowSnapError? {
      if readBoolAttribute("AXMinimized", on: window) == true {
        return .windowMinimized
      }
      if readBoolAttribute("AXFullScreen", on: window) == true {
        return .windowFullScreen
      }
      return nil
    }

    private func readBoolAttribute(_ name: String, on element: AXUIElement) -> Bool? {
      var value: CFTypeRef?
      let status = AXUIElementCopyAttributeValue(element, name as CFString, &value)
      guard status == .success, let number = value as? NSNumber else { return nil }
      return number.boolValue
    }

    private func readFrame(of window: AXUIElement) -> SnapRect? {
      var positionValue: CFTypeRef?
      var sizeValue: CFTypeRef?
      guard
        AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &positionValue)
          == .success,
        AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeValue)
          == .success,
        let positionValue,
        let sizeValue,
        CFGetTypeID(positionValue) == AXValueGetTypeID(),
        CFGetTypeID(sizeValue) == AXValueGetTypeID()
      else { return nil }

      var origin = CGPoint.zero
      var size = CGSize.zero
      guard
        AXValueGetValue(positionValue as! AXValue, .cgPoint, &origin),
        AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
      else { return nil }

      return SnapRect(x: origin.x, y: origin.y, width: size.width, height: size.height)
    }
  }

  /// Watches global mouse drags to snap windows released at an exposed top display edge.
  ///
  /// Verifies the focused window's origin actually moved between mouse-down and mouse-up so
  /// dragging text, files, or sliders never triggers a snap. Removed synchronously in `stop()`.
  @MainActor
  final class SystemDragToTopWatcher: DragToTopWatcher {
    private let snapper: any WindowSnapper
    private var monitorToken: Any?
    private var dragStartWindowFrame: SnapRect?
    private var didDragWindow = false

    init(snapper: any WindowSnapper) {
      self.snapper = snapper
    }

    isolated deinit {
      stop()
    }

    func start(onTopEdgeDrag: @escaping @MainActor @Sendable (SnapZone) -> Void) {
      stop()
      let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
      monitorToken = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
        MainActor.assumeIsolated {
          self?.handleEvent(event, onTopEdgeDrag: onTopEdgeDrag)
        }
      }
    }

    func stop() {
      if let token = monitorToken {
        NSEvent.removeMonitor(token)
        monitorToken = nil
      }
      dragStartWindowFrame = nil
      didDragWindow = false
    }

    private func handleEvent(
      _ event: NSEvent,
      onTopEdgeDrag: @escaping @MainActor @Sendable (SnapZone) -> Void
    ) {
      switch event.type {
      case .leftMouseDown:
        if case .success(let frame) = snapper.focusedWindowFrame() {
          dragStartWindowFrame = frame
        } else {
          dragStartWindowFrame = nil
        }
        didDragWindow = false
      case .leftMouseDragged:
        guard let start = dragStartWindowFrame, !didDragWindow else { return }
        if case .success(let current) = snapper.focusedWindowFrame() {
          let moved = abs(current.x - start.x) > 4.0 || abs(current.y - start.y) > 4.0
          if moved { didDragWindow = true }
        }
      case .leftMouseUp:
        defer {
          dragStartWindowFrame = nil
          didDragWindow = false
        }
        guard didDragWindow else { return }
        let location = NSEvent.mouseLocation
        let displays = snapper.displays()
        if let zone = WindowSnapGeometry.dragToTopZone(
          pointX: location.x,
          pointY: location.y,
          in: displays
        ) {
          onTopEdgeDrag(zone)
        }
      default:
        break
      }
    }
  }
#endif
