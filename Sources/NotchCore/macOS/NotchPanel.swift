#if os(macOS)
  import AppKit

  /// Borderless overlay that never activates the app or takes focus from the user's work.
  final class NotchPanel: NSPanel {
    /// The Command Palette needs the keyboard; every other mode must leave it alone.
    var acceptsKeyboard = false
    var onCancel: () -> Void = {}

    override var canBecomeKey: Bool { acceptsKeyboard }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
      onCancel()
    }

    init() {
      super.init(
        contentRect: .zero,
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: true
      )
      level = .statusBar
      collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
      backgroundColor = .clear
      isOpaque = false
      // The notch draws its own: a system shadow would be recomputed for every animation frame.
      hasShadow = false
      ignoresMouseEvents = true
      hidesOnDeactivate = false
      isReleasedWhenClosed = false
      animationBehavior = .none
    }

    /// AppKit would otherwise push the panel below the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
      frameRect
    }
  }
#endif
