#if os(macOS)
  import AppKit
  import MacInputPanelCore

  /// Borderless floating panel that never activates the app or takes focus from the user's work.
  final class MiniPlayerPanel: FloatingInputPanel {
    init() {
      super.init(
        acceptsKey: false,
        collectionBehavior: [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle],
        hasShadow: true,
        isHiddenFromScreenCapture: true,
        closesOnResignKey: false,
        closesOnEscape: false,
        constrainsFrameToScreen: false
      )
    }
  }
#endif
