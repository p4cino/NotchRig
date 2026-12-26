#if os(macOS)
  import AppKit
  import SwiftUI

  /// Transparent layer that lets the user drag a finished download into another app.
  ///
  /// SwiftUI's `onDrag` would hand over a copy made in `~/Library/Caches`. This writes the
  /// original's URL to the pasteboard, as Finder does. `resolve` runs when the drag starts and
  /// returns `nil` if the file is gone, in which case nothing is dragged.
  struct FileDragSource: NSViewRepresentable {
    let resolve: @MainActor () -> URL?

    func makeNSView(context: Context) -> FileDragView {
      FileDragView(resolve: resolve)
    }

    func updateNSView(_ view: FileDragView, context: Context) {
      view.resolve = resolve
    }
  }

  final class FileDragView: NSView, NSDraggingSource {
    private static let iconSize = CGSize(width: 36, height: 36)

    var resolve: @MainActor () -> URL?

    init(resolve: @escaping @MainActor () -> URL?) {
      self.resolve = resolve
      super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("FileDragView is created in code only")
    }

    /// The panel is never the key window, so the first click must already count.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Claims the click, so that the drag that follows is sent here.
    override func mouseDown(with event: NSEvent) {}

    override func mouseDragged(with event: NSEvent) {
      // Checked now, not when the row was drawn: the file may have been moved since.
      guard let file = MainActor.assumeIsolated({ resolve() }) else { return }
      let pointer = convert(event.locationInWindow, from: nil)
      let frame = CGRect(origin: pointer, size: Self.iconSize)
        .offsetBy(dx: -Self.iconSize.width / 2, dy: -Self.iconSize.height / 2)
      let item = NSDraggingItem(pasteboardWriter: file as NSURL)
      item.setDraggingFrame(frame, contents: NSWorkspace.shared.icon(forFile: file.path))
      beginDraggingSession(with: [item], event: event, source: self)
    }

    /// Never offers `.move`: Finder would then take the original away from its folder.
    func draggingSession(
      _ session: NSDraggingSession,
      sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
      context == .outsideApplication ? [.copy, .link] : []
    }
  }
#endif
