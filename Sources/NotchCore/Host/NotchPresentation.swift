import Foundation

/// Material drawn behind the notch content.
public enum NotchSurface: Hashable, Sendable {
  case glass
  case black
}

/// Everything the window layer needs to draw the notch, derived purely from the core state.
public struct NotchPresentation: Hashable, Sendable {
  private static let compactNotchCornerRadius: CGFloat = 10
  private static let expandedCornerRadius: CGFloat = 24
  private static let compactEarRadius: CGFloat = 6
  private static let expandedEarRadius: CGFloat = 14

  /// Frame of the transparent window. It depends only on the display.
  public let canvas: CGRect
  /// Frame of the invisible drop-target window behind the compact notch, or `nil` when no active
  /// plugin accepts files or the Command Palette is open.
  public let fileDropFrame: CGRect?
  /// Frame of the visible notch inside `canvas`, in global coordinates.
  public let frame: CGRect
  public let surface: NotchSurface
  /// How dark the glass surface is, `0...1`. Meaningless while `surface` is `.black`.
  public let glassDarkness: Double
  public let cornerRadius: CGFloat
  /// `false` when the window continues the top edge of the display.
  public let roundsTopCorners: Bool
  /// Radius of the concave corners that blend the notch into the top edge. They lie outside `frame`.
  public let earRadius: CGFloat
  /// Height at the top of `frame` that must stay opaque black, because the camera housing is there.
  public let opaqueHeight: CGFloat
  /// Whether a thin highlight outlines the notch. It would give a compact notch away.
  public let hasHighlight: Bool
  public let acceptsKeyboard: Bool
  public let isHiddenFromScreenCapture: Bool

  public init(
    geometry: NotchGeometry,
    mode: NotchHostModel.Mode,
    hasActivities: Bool,
    hasFileDropTarget: Bool = false,
    settings: NotchSettings.Values
  ) {
    let isCompact = mode == .compact
    let isNotch = geometry.style == .notch

    canvas = geometry.canvasFrame
    let compact = geometry.compactFrame(hasActivities: hasActivities)
    frame = isCompact ? compact : geometry.expandedFrame(hasActivities: hasActivities)
    let dropRect = compact.intersection(frame)
    fileDropFrame =
      hasFileDropTarget && mode != .commandPalette && !dropRect.isNull && !dropRect.isEmpty
      ? dropRect : nil
    // A compact notch is always black, since any other material would reveal the outline of the
    // camera housing.
    surface = settings.theme == .liquidGlass && !(isNotch && isCompact) ? .glass : .black
    glassDarkness = NotchGlassStyle.clamped(settings.glassDarkness)
    cornerRadius =
      switch (isCompact, isNotch) {
      case (true, true): Self.compactNotchCornerRadius
      case (true, false): frame.height / 2
      case (false, _): Self.expandedCornerRadius
      }
    roundsTopCorners = !isNotch
    earRadius =
      switch (isNotch, isCompact) {
      case (false, _): 0
      // An idle notch matches the camera housing exactly.
      case (true, true): hasActivities ? Self.compactEarRadius : 0
      case (true, false): Self.expandedEarRadius
      }
    opaqueHeight = geometry.obscuredHeight
    hasHighlight = !(isNotch && isCompact)
    acceptsKeyboard = mode == .commandPalette
    isHiddenFromScreenCapture = settings.isHiddenFromScreenCapture
  }
}
