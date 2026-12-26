#if os(macOS)
  import AppKit

  /// Draws the notch material behind the content and reports hover, horizontal swipes and
  /// file drags.
  final class NotchSurfaceView: NSView {
    var onPointerEntered: () -> Void = {}
    var onPointerExited: () -> Void = {}
    var onSwipe: (SwipeRecognizer.Direction) -> Void = { _ in }
    /// Returns whether the files may be dropped.
    var onFileDragEntered: () -> Bool = { false }
    var onFileDragExited: () -> Void = {}
    /// Returns whether the files were taken.
    var onFilesDropped: ([URL]) -> Bool = { _ in false }

    private let content: NSView
    private let glass = NSGlassEffectView()
    private let black = NSView()
    private var surface: NotchSurface?
    private var swipeRecognizer = SwipeRecognizer()

    init(content: NSView) {
      self.content = content
      super.init(frame: .zero)
      content.translatesAutoresizingMaskIntoConstraints = false
      black.wantsLayer = true
      black.layer?.backgroundColor = .black
      black.layer?.cornerCurve = .continuous
      black.layer?.masksToBounds = true
      addTrackingArea(
        NSTrackingArea(
          rect: .zero,
          options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
          owner: self
        )
      )
      registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("NotchSurfaceView is created in code only")
    }

    override func mouseEntered(with event: NSEvent) {
      onPointerEntered()
    }

    override func mouseExited(with event: NSEvent) {
      onPointerExited()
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

    // MARK: File drags

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
      guard let operation = acceptedDragOperation(for: sender), onFileDragEntered() else {
        return []
      }
      return operation
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
      guard let operation = acceptedDragOperation(for: sender), onFileDragEntered() else {
        return []
      }
      return operation
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
      if let sender, startedInThisApp(sender) { return }
      onFileDragExited()
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
      guard !startedInThisApp(sender) else { return false }
      let urls = sender.draggingPasteboard.readObjects(
        forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
      return onFilesDropped(urls as? [URL] ?? [])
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

    /// A file dragged out of the notch must neither return to it nor collapse it midway.
    private func startedInThisApp(_ drag: any NSDraggingInfo) -> Bool {
      drag.draggingSource != nil
    }

    func apply(_ presentation: NotchPresentation) {
      if surface != presentation.surface {
        surface = presentation.surface
        install(presentation.surface)
      }
      glass.cornerRadius = presentation.cornerRadius
      black.layer?.cornerRadius = presentation.cornerRadius
      // Layer coordinates start at the bottom, so `minY` is the lower edge.
      black.layer?.maskedCorners =
        presentation.roundsTopCorners
        ? [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        : [.layerMinXMinYCorner, .layerMaxXMinYCorner]
    }

    private func install(_ surface: NotchSurface) {
      glass.contentView = nil
      glass.removeFromSuperview()
      content.removeFromSuperview()
      black.removeFromSuperview()

      switch surface {
      case .glass:
        appearance = nil
        glass.contentView = content
        fill(self, with: glass)
      case .black:
        appearance = NSAppearance(named: .darkAqua)
        fill(black, with: content)
        fill(self, with: black)
      }
    }

    private func fill(_ container: NSView, with view: NSView) {
      view.translatesAutoresizingMaskIntoConstraints = false
      container.addSubview(view)
      NSLayoutConstraint.activate([
        view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        view.topAnchor.constraint(equalTo: container.topAnchor),
        view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
      ])
    }
  }
#endif
