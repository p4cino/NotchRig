import Foundation

/// How dark the Liquid Glass notch is, mapped from the single "Glass darkness" slider to the layers
/// that `NotchBackground` stacks. Pure arithmetic, so it is tested without SwiftUI.
///
/// `0` is the widget look: the system glass with no black layer, so the wallpaper shows through.
/// `1` is the former look: a black tint under an almost opaque black gradient. In between, every
/// layer moves smoothly, so no value is special and none can look broken.
public struct NotchGlassStyle: Equatable, Sendable {
  public static let darknessRange: ClosedRange<Double> = 0...1
  /// Close to the widget look, with just enough black to keep white text readable on a bright
  /// wallpaper. See the glass paragraph of ARCHITECTURE.md for how the number was chosen.
  public static let defaultDarkness = 0.5

  /// Black tint passed to `glassEffect`.
  public let tintOpacity: Double
  /// Black gradient over the glass, below the camera housing: its upper end.
  public let scrimTopOpacity: Double
  /// The same gradient at the bottom edge of the notch.
  public let scrimBottomOpacity: Double
  /// Where a camera housing is, the scrim fades from opaque black to this just below it, and then
  /// on to `scrimBottomOpacity`. At the dark end it is fully black, so the old look is kept.
  public let scrimBelowHousingOpacity: Double
  /// White specular edge at the top of the outline, below the camera housing.
  public let edgeTopOpacity: Double
  /// The same edge at the bottom of the outline.
  public let edgeBottomOpacity: Double

  /// `darkness` is clamped to `0...1`. A value that is not a number gives the default.
  public init(darkness: Double) {
    let amount = Self.clamped(darkness)
    tintOpacity = Self.interpolate(from: 0, to: 0.3, by: amount)
    scrimTopOpacity = Self.interpolate(from: 0, to: 0.7, by: amount)
    scrimBottomOpacity = Self.interpolate(from: 0, to: 0.55, by: amount)
    scrimBelowHousingOpacity = max(
      scrimTopOpacity, Self.interpolate(from: 0, to: 1, by: amount * amount))
    edgeTopOpacity = Self.interpolate(from: 0.5, to: 0.1, by: amount)
    edgeBottomOpacity = Self.interpolate(from: 0.16, to: 0.1, by: amount)
  }

  /// The style while Reduce Transparency or Increase Contrast is on: a nearly opaque black surface,
  /// whatever the slider says, so text never depends on what lies behind the notch.
  public init(darkness: Double, reduceTransparency: Bool, increaseContrast: Bool) {
    if reduceTransparency || increaseContrast {
      self = Self.accessible
    } else {
      self.init(darkness: darkness)
    }
  }

  /// Black at 92 % over the darkest tint, darker than the dark end of the slider.
  public static let accessible = Self(
    tintOpacity: 0.3, scrimTopOpacity: 0.92, scrimBottomOpacity: 0.92,
    scrimBelowHousingOpacity: 1, edgeTopOpacity: 0.1, edgeBottomOpacity: 0.1)

  private init(
    tintOpacity: Double, scrimTopOpacity: Double, scrimBottomOpacity: Double,
    scrimBelowHousingOpacity: Double, edgeTopOpacity: Double, edgeBottomOpacity: Double
  ) {
    self.tintOpacity = tintOpacity
    self.scrimTopOpacity = scrimTopOpacity
    self.scrimBottomOpacity = scrimBottomOpacity
    self.scrimBelowHousingOpacity = scrimBelowHousingOpacity
    self.edgeTopOpacity = edgeTopOpacity
    self.edgeBottomOpacity = edgeBottomOpacity
  }

  public static func clamped(_ darkness: Double) -> Double {
    guard !darkness.isNaN else { return defaultDarkness }
    return min(max(darkness, darknessRange.lowerBound), darknessRange.upperBound)
  }

  private static func interpolate(from start: Double, to end: Double, by amount: Double) -> Double {
    // Exact at both ends, whatever the rounding of `start + (end - start) * amount`.
    switch amount {
    case 0: start
    case 1: end
    default: start + (end - start) * amount
    }
  }
}
