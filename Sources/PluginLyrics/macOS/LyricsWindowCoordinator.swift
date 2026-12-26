#if os(macOS)
  /// Connects `LyricsModel` window hooks to the floating strip and pop-out controllers.
  @MainActor
  final class LyricsWindowCoordinator: LyricsWindowHooks {
    private let stripController: LyricsStripPanelController
    private let popOutController: LyricsPopOutWindowController

    init(model: LyricsModel) {
      stripController = LyricsStripPanelController(model: model)
      popOutController = LyricsPopOutWindowController(model: model)
    }

    func updateStrip() {
      stripController.update()
    }

    func setPopOutVisible(_ isVisible: Bool) {
      popOutController.setVisible(isVisible)
    }

    func closeAll() {
      stripController.close()
      popOutController.close()
    }
  }
#endif
