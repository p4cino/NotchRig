#if os(macOS)
  import AppKit
  import SwiftUI

  /// Transparent layer that lets the user drag a file into another app.
  ///
  /// SwiftUI's `onDrag` is not enough: for a file URL it hands over a copy that it makes in
  /// `~/Library/Caches`. This writes the original's URL to the pasteboard, as Finder does.
  struct FileDragSource: NSViewRepresentable {
    let file: URL

    func makeNSView(context: Context) -> FileDragView {
      FileDragView(file: file)
    }

    func updateNSView(_ view: FileDragView, context: Context) {
      view.file = file
    }
  }

  final class FileDragView: NSView, NSDraggingSource {
    private static let iconSize = CGSize(width: 36, height: 36)

    var file: URL

    init(file: URL) {
      self.file = file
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
      let pointer = convert(event.locationInWindow, from: nil)
      let frame = CGRect(origin: pointer, size: Self.iconSize)
        .offsetBy(dx: -Self.iconSize.width / 2, dy: -Self.iconSize.height / 2)
      let item = draggingItem
      item.setDraggingFrame(frame, contents: NSWorkspace.shared.icon(forFile: file.path))
      beginDraggingSession(with: [item], event: event, source: self)
    }

    var draggingItem: NSDraggingItem {
      NSDraggingItem(pasteboardWriter: file as NSURL)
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
