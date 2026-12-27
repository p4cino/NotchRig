/// The window that shows the script beneath the camera, outside the notch. The model decides when
/// it exists; the platform code only draws it.
@MainActor
protocol TeleprompterPanelPresenting: AnyObject {
  /// Orders the panel in. Showing twice has no further effect.
  func show(model: TeleprompterModel)
  /// Orders it out and releases everything it watches. Safe to call when nothing is shown.
  func hide()
}

/// For platforms without a window system, where the panel does not exist.
@MainActor
final class TeleprompterNoPanel: TeleprompterPanelPresenting {
  func show(model: TeleprompterModel) {}
  func hide() {}
}
