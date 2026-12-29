#if os(macOS)
  import AppKit
  import SwiftUI

  /// Borderless, non-activating floating panel shared across input pop-outs, ambient strips,
  /// mini-players, and full-screen overlays.
  open class FloatingInputPanel: NSPanel {
    public var onClose: (() -> Void)?
    public var acceptsKey: Bool
    public var closesOnResignKey: Bool
    public var closesOnEscape: Bool
    public var preservesKeyDuringMarkedText: Bool
    public var constrainsFrameToScreen: Bool

    open override var canBecomeKey: Bool { acceptsKey }
    open override var canBecomeMain: Bool { false }

    public init(
      contentRect: NSRect = .zero,
      defer deferFlag: Bool = true,
      acceptsKey: Bool = true,
      level: NSWindow.Level = .floating,
      collectionBehavior: NSWindow.CollectionBehavior = [
        .canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle,
      ],
      hasShadow: Bool = true,
      ignoresMouseEvents: Bool = false,
      hidesOnDeactivate: Bool = false,
      isHiddenFromScreenCapture: Bool = true,
      closesOnResignKey: Bool = true,
      closesOnEscape: Bool = true,
      preservesKeyDuringMarkedText: Bool = false,
      constrainsFrameToScreen: Bool = true,
      appearance: NSAppearance? = nil
    ) {
      self.acceptsKey = acceptsKey
      self.closesOnResignKey = closesOnResignKey
      self.closesOnEscape = closesOnEscape
      self.preservesKeyDuringMarkedText = preservesKeyDuringMarkedText
      self.constrainsFrameToScreen = constrainsFrameToScreen
      super.init(
        contentRect: contentRect,
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: deferFlag
      )
      self.level = level
      self.collectionBehavior = collectionBehavior
      backgroundColor = .clear
      isOpaque = false
      self.hasShadow = hasShadow
      self.ignoresMouseEvents = ignoresMouseEvents
      self.hidesOnDeactivate = hidesOnDeactivate
      sharingType = isHiddenFromScreenCapture ? .none : .readOnly
      isReleasedWhenClosed = false
      animationBehavior = .none
      if let appearance {
        self.appearance = appearance
      }
    }

    open override func cancelOperation(_ sender: Any?) {
      if closesOnEscape {
        onClose?()
      }
    }

    open override func resignKey() {
      super.resignKey()
      guard closesOnResignKey else { return }
      if preservesKeyDuringMarkedText,
        let textView = firstResponder as? NSTextView,
        textView.hasMarkedText()
      {
        return
      }
      onClose?()
    }

    open override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
      constrainsFrameToScreen ? super.constrainFrameRect(frameRect, to: screen) : frameRect
    }
  }

  /// Placement helpers for floating panels across single- and multi-display setups.
  @MainActor
  public enum FloatingPanelPositioner {
    public static func screenUnderPointer() -> NSScreen? {
      let pointer = NSEvent.mouseLocation
      return NSScreen.screens.first { $0.frame.contains(pointer) }
        ?? NSScreen.main
        ?? NSScreen.screens.first
    }

    public static func placeTopCentered(
      _ panel: NSPanel,
      topOffset: CGFloat = 80,
      on screen: NSScreen? = nil
    ) {
      guard let frame = (screen ?? screenUnderPointer())?.visibleFrame else { return }
      let size = panel.frame.size
      panel.setFrameOrigin(
        CGPoint(x: frame.midX - size.width / 2, y: frame.maxY - size.height - topOffset)
      )
    }
  }

  /// Presents a SwiftUI view inside a top-centered `FloatingInputPanel` with clean teardown.
  @MainActor
  public final class FloatingSwiftUIPanelPresenter {
    public private(set) var panel: FloatingInputPanel?

    public init() {}

    @discardableResult
    public func present<Content: View>(
      content: Content,
      topOffset: CGFloat = 80,
      isHiddenFromScreenCapture: Bool = true,
      preservesKeyDuringMarkedText: Bool = false,
      onClose: @escaping @MainActor () -> Void
    ) -> FloatingInputPanel {
      dismiss()
      let panel = FloatingInputPanel(
        isHiddenFromScreenCapture: isHiddenFromScreenCapture,
        preservesKeyDuringMarkedText: preservesKeyDuringMarkedText
      )
      let hosting = NSHostingView(rootView: content)
      panel.contentView = hosting
      panel.setContentSize(hosting.fittingSize)
      panel.onClose = onClose
      FloatingPanelPositioner.placeTopCentered(panel, topOffset: topOffset)
      self.panel = panel
      panel.makeKeyAndOrderFront(nil)
      return panel
    }

    public func dismiss() {
      guard let panel else { return }
      self.panel = nil
      panel.onClose = nil
      panel.contentView = nil
      panel.orderOut(nil)
    }

    isolated deinit {
      dismiss()
    }
  }
#endif
