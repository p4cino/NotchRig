#if os(macOS)
  import AppKit
  import SwiftUI

  /// Transparent layer that lets the user drag a converted file into another app.
  ///
  /// Writes the original output file URL to `NSPasteboard` (matching `PluginDownloadsActivity` and
  /// `PluginFileShelf`), resolving the URL when the drag starts so deleted or invalidated outputs
  /// cannot be dragged.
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

    /// The notch panel is never the key window, so the first click must already count.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Claims the click so that the drag that follows is sent here.
    override func mouseDown(with event: NSEvent) {}

    override func mouseDragged(with event: NSEvent) {
      guard let file = MainActor.assumeIsolated({ resolve() }) else { return }
      let pointer = convert(event.locationInWindow, from: nil)
      let frame = CGRect(origin: pointer, size: Self.iconSize)
        .offsetBy(dx: -Self.iconSize.width / 2, dy: -Self.iconSize.height / 2)
      let item = NSDraggingItem(pasteboardWriter: file as NSURL)
      item.setDraggingFrame(frame, contents: NSWorkspace.shared.icon(forFile: file.path))
      beginDraggingSession(with: [item], event: event, source: self)
    }

    /// Offers `.copy` only, and only outside this app. Never `.move` (Finder would move the file out
    /// of the temp session folder) and never `.link` (an alias to a file in the private session folder
    /// dangles once the session is cleared, and some apps would store the alias instead of the data).
    nonisolated static func allowedOperations(for context: NSDraggingContext) -> NSDragOperation {
      context == .outsideApplication ? [.copy] : []
    }

    func draggingSession(
      _ session: NSDraggingSession,
      sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
      Self.allowedOperations(for: context)
    }
  }
#endif
