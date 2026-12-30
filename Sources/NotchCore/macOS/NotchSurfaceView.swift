#if os(macOS)
  import AppKit
  import SwiftUI

  /// Hosts the notch content and reports pointer movement, horizontal swipes and file drags.
  ///
  /// The view fills the whole canvas, which is larger than the visible notch. Outside
  /// `interactiveFrame` it lets everything through.
  final class NotchSurfaceView: FileDropView {
    var onSwipe: (SwipeRecognizer.Direction) -> Void = { _ in }

    /// Frame of the visible notch in window coordinates.
    var interactiveFrame = CGRect.zero

    private var swipeRecognizer = SwipeRecognizer()

    init(content: NSView) {
      super.init()
      // The notch is dark in every theme, like the bezel it grows out of.
      appearance = NSAppearance(named: .darkAqua)
      content.frame = bounds
      content.autoresizingMask = [.width, .height]
      addSubview(content)
      // Enter and exit events only prompt a new look at the pointer, so spurious ones are harmless.
      addTrackingArea(
        NSTrackingArea(
          rect: .zero,
          options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
          owner: self
        )
      )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("NotchSurfaceView is created in code only")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      let location = convert(point, from: superview)
      guard interactiveFrame.containsBoundaryPointer(convert(location, to: nil)) else { return nil }
      return super.hitTest(point)
    }

    override func accepts(_ location: CGPoint) -> Bool {
      interactiveFrame.containsBoundaryPointer(location)
    }

    override func mouseEntered(with event: NSEvent) {
      onPointerActivity()
    }

    override func mouseExited(with event: NSEvent) {
      onPointerActivity()
    }

    override func mouseMoved(with event: NSEvent) {
      onPointerActivity()
    }

    override func scrollWheel(with event: NSEvent) {
      // Mouse wheels and the momentum after a swipe have no phase of their own.
      switch event.phase {
      case .began:
        swipeRecognizer.begin()
      case .changed:
        let direction = swipeRecognizer.move(
          deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY)
        if let direction {
          onSwipe(direction)
        }
      default:
        break
      }
    }
  }

  /// The panel is key only for the Command Palette, so in every other mode the first click must
  /// already count.
  final class NotchHostingView: NSHostingView<NotchHostView> {
    init(hub: NotchRig) {
      super.init(rootView: NotchHostView(hub: hub))
      // The window has a fixed frame, and the content avoids the camera housing on its own.
      sizingOptions = []
      safeAreaRegions = []
    }

    @available(*, unavailable)
    required init(rootView: NotchHostView) {
      fatalError("NotchHostingView is created with a hub")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("NotchHostingView is created in code only")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  }
#endif
