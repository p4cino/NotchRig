#if os(macOS)
  import AppKit

  /// Receives files dragged onto the notch.
  ///
  /// `NotchWindowController` also puts a bare one in a window of its own behind the compact notch. The
  /// canvas stays click-through until the pointer is over the notch, and AppKit picks the target of a
  /// drag before that takes effect, so a quick drop would miss the canvas.
  class FileDropView: NSView {
    /// The pointer may have moved. Where it is must be read from `NSEvent.mouseLocation`.
    var onPointerActivity: () -> Void = {}
    /// Returns whether the files may be dropped.
    var onFileDragEntered: () -> Bool = { false }
    /// Returns whether the files were taken.
    var onFilesDropped: ([URL]) -> Bool = { _ in false }

    init() {
      super.init(frame: .zero)
      registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("FileDropView is created in code only")
    }

    /// Whether files may be dropped at this point of the window.
    func accepts(_ location: CGPoint) -> Bool { true }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
      dragOperation(for: sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
      dragOperation(for: sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
      onPointerActivity()
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
      onPointerActivity()
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
      guard accepts(sender.draggingLocation), !startedInThisApp(sender) else { return false }
      let urls = sender.draggingPasteboard.readObjects(
        forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
      return onFilesDropped(urls as? [URL] ?? [])
    }

    private func dragOperation(for sender: any NSDraggingInfo) -> NSDragOperation {
      guard
        accepts(sender.draggingLocation),
        let operation = acceptedDragOperation(for: sender),
        onFileDragEntered()
      else { return [] }
      return operation
    }

    private func acceptedDragOperation(for sender: any NSDraggingInfo) -> NSDragOperation? {
      guard
        !startedInThisApp(sender),
        sender.draggingPasteboard.canReadObject(
          forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
      else { return nil }
      let offered = sender.draggingSourceOperationMask
      // Never answer `.move` or `.delete`: the source could then remove the user's file.
      return [NSDragOperation.copy, .link, .generic].first(where: offered.contains)
    }

    /// A file dragged out of the notch must not return to it.
    private func startedInThisApp(_ drag: any NSDraggingInfo) -> Bool {
      drag.draggingSource != nil
    }
  }
#endif
