/// The window that shows the script beneath the camera, outside the notch. The model decides when
/// it exists; the platform code only draws it.
@MainActor
protocol TeleprompterPanelPresenting: AnyObject {
  /// Puts the panel on a screen, with a new view. Returns false when there is nowhere to show it.
  func show(model: TeleprompterModel) -> Bool
  /// Takes the panel down and releases the model, the view and everything it watches. Safe to call
  /// when nothing is shown.
  func hide()
}

/// For platforms without a window system, where the panel does not exist.
@MainActor
final class TeleprompterNoPanel: TeleprompterPanelPresenting {
  func show(model: TeleprompterModel) -> Bool { false }
  func hide() {}
}
