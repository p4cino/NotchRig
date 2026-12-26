#if os(macOS)
  import AppKit

  /// Borderless floating panel that never activates the app or takes focus from the user's work.
  final class MiniPlayerPanel: NSPanel {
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
      hasShadow = true
      hidesOnDeactivate = false
      isReleasedWhenClosed = false
      animationBehavior = .none
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
      frameRect
    }
  }
#endif
