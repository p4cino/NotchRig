#if os(macOS)
  import SwiftUI

  /// Outline of the notch: continuous corners at the bottom and, where it hangs from the top edge,
  /// concave ears that blend it into the bezel.
  ///
  /// The ears are part of the rectangle, so the body is narrower by one `earRadius` on each side.
  struct NotchShape: InsettableShape {
    var earRadius: CGFloat
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    private var insetAmount: CGFloat = 0

    init(earRadius: CGFloat, topRadius: CGFloat, bottomRadius: CGFloat) {
      self.earRadius = earRadius
      self.topRadius = topRadius
      self.bottomRadius = bottomRadius
    }

    init(_ presentation: NotchPresentation) {
      earRadius = presentation.earRadius
      topRadius = presentation.roundsTopCorners ? presentation.cornerRadius : 0
      bottomRadius = presentation.cornerRadius
    }

    var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
      get { AnimatablePair(earRadius, AnimatablePair(topRadius, bottomRadius)) }
      set {
        earRadius = newValue.first
        topRadius = newValue.second.first
        bottomRadius = newValue.second.second
      }
    }

    func inset(by amount: CGFloat) -> Self {
      var copy = self
      copy.insetAmount += amount
      return copy
    }

    func path(in rect: CGRect) -> Path {
      let inset = max(0, insetAmount)
      guard inset > 0 else {
        return Self.tracedPath(
          in: rect, earRadius: earRadius, topRadius: topRadius, bottomRadius: bottomRadius)
      }
      return Self.tracedPath(
        in: rect.insetBy(dx: inset, dy: inset),
        earRadius: earRadius,
        topRadius: max(0, topRadius - inset),
        bottomRadius: max(0, bottomRadius - inset))
    }

    private static func tracedPath(
      in rect: CGRect,
      earRadius: CGFloat,
      topRadius: CGFloat,
      bottomRadius: CGFloat
    ) -> Path {
      guard !rect.isNull, !rect.isInfinite, rect.size.width > 0, rect.size.height > 0,
        rect.size.width.isFinite, rect.size.height.isFinite,
        rect.origin.x.isFinite, rect.origin.y.isFinite
      else { return Path() }
      // A spring overshoots, so any radius can briefly be negative or exceed the frame.
      let ear = min(max(0, earRadius), rect.width / 2, rect.height)
      guard ear > 0.001 else {
        let maxCorner = min(rect.width, rect.height) / 2
        let top = min(max(0, topRadius), maxCorner)
        let bottom = min(max(0, bottomRadius), maxCorner)
        return UnevenRoundedRectangle(
          topLeadingRadius: top, bottomLeadingRadius: bottom,
          bottomTrailingRadius: bottom, topTrailingRadius: top, style: .continuous
        ).path(in: rect)
      }
      let body = rect.insetBy(dx: ear, dy: 0)
      let bottom = min(max(0, bottomRadius), body.width / 2, max(0, rect.height - ear))
      // Quarter-circle cubic Bezier handle factor.
      let handle = bottom * 0.5522847498307936
      return Path { path in
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addQuadCurve(
          to: CGPoint(x: body.minX, y: rect.minY + ear),
          control: CGPoint(x: body.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: body.minX, y: rect.maxY - bottom))
        if bottom > 0 {
          path.addCurve(
            to: CGPoint(x: body.minX + bottom, y: rect.maxY),
            control1: CGPoint(x: body.minX, y: rect.maxY - bottom + handle),
            control2: CGPoint(x: body.minX + bottom - handle, y: rect.maxY))
        }
        path.addLine(to: CGPoint(x: body.maxX - bottom, y: rect.maxY))
        if bottom > 0 {
          path.addCurve(
            to: CGPoint(x: body.maxX, y: rect.maxY - bottom),
            control1: CGPoint(x: body.maxX - bottom + handle, y: rect.maxY),
            control2: CGPoint(x: body.maxX, y: rect.maxY - bottom + handle))
        }
        path.addLine(to: CGPoint(x: body.maxX, y: rect.minY + ear))
        path.addQuadCurve(
          to: CGPoint(x: rect.maxX, y: rect.minY),
          control: CGPoint(x: body.maxX, y: rect.minY))
        path.closeSubpath()
      }
    }
  }

  /// Material of the notch: opaque black, or Liquid Glass like a macOS widget.
  ///
  /// The glass is the system material with a black tint and a black scrim whose strength follows
  /// `presentation.glassDarkness` (see `NotchGlassStyle`), and a thin white specular edge that is
  /// brightest at the top. Where the camera housing is, the top stays opaque black at any darkness,
  /// so the physical notch never looks cut. Reduce Transparency and Increase Contrast select a
  /// nearly opaque black style.
  struct NotchBackground: View {
    /// Length of the fade from the opaque housing into the glass, in points.
    private static let housingFade: CGFloat = 14

    let presentation: NotchPresentation

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
      let shape = NotchShape(presentation)
      let isGlass = presentation.surface == .glass
      let style = glassStyle
      ZStack {
        if !isGlass && presentation.hasHighlight {
          RoundedRectangle(cornerRadius: max(0, presentation.cornerRadius), style: .continuous)
            .fill(.black)
            .padding(.horizontal, max(0, presentation.earRadius))
            .shadow(color: .black.opacity(0.4), radius: 14, y: 6)
            .transition(.opacity)
        }
        if isGlass {
          outerShadow(shape)
          Color.clear
            .glassEffect(.regular.tint(.black.opacity(style.tintOpacity)), in: shape)
            .transition(.opacity)
        }
        shape
          .fill(scrim(style))
          .opacity(isGlass ? 1 : 0)
        shape
          .fill(.black)
          .opacity(isGlass ? 0 : 1)
        shape
          .strokeBorder(edge(style, isGlass: isGlass), lineWidth: 1)
          .opacity(presentation.hasHighlight ? 1 : 0)
      }
    }

    /// Soft shadow of a widget. Only the part outside the outline is drawn: a shadow under the
    /// translucent glass would show through it.
    private func outerShadow(_ shape: NotchShape) -> some View {
      shape
        .fill(.black)
        .shadow(color: .black.opacity(0.28), radius: 12, y: 5)
        .mask {
          Rectangle()
            .padding(-60)
            .overlay { shape.fill(.black).blendMode(.destinationOut) }
            .compositingGroup()
        }
        .allowsHitTesting(false)
    }

    private var glassStyle: NotchGlassStyle {
      NotchGlassStyle(
        darkness: presentation.glassDarkness,
        reduceTransparency: reduceTransparency,
        increaseContrast: contrast == .increased)
    }

    /// Black over the glass: fully opaque at the camera housing, then the style's gradient.
    private func scrim(_ style: NotchGlassStyle) -> LinearGradient {
      let top = Color.black.opacity(style.scrimTopOpacity)
      guard presentation.opaqueHeight > 0 else {
        return LinearGradient(
          colors: [top, .black.opacity(style.scrimBottomOpacity)], startPoint: .top,
          endPoint: .bottom)
      }
      return LinearGradient(
        stops: [
          .init(color: .black, location: 0),
          .init(color: .black, location: opaquePart),
          .init(
            color: .black.opacity(style.scrimBelowHousingOpacity),
            location: min(1, opaquePart + housingFadePart)),
          .init(color: .black.opacity(style.scrimBottomOpacity), location: 1),
        ], startPoint: .top, endPoint: .bottom)
    }

    /// Thin specular edge. It fades in below the bezel: a line along the camera housing would
    /// reveal its outline. Classic Black keeps the faint edge it always had.
    private func edge(_ style: NotchGlassStyle, isGlass: Bool) -> LinearGradient {
      let upper = isGlass ? style.edgeTopOpacity : 0.1
      let lower = isGlass ? style.edgeBottomOpacity : 0.1
      let top = Color.white.opacity(presentation.roundsTopCorners ? upper : 0)
      return LinearGradient(
        stops: [
          .init(color: top, location: 0),
          .init(color: top, location: opaquePart),
          .init(
            color: .white.opacity(upper), location: min(1, opaquePart + (isGlass ? 0.04 : 0.2))),
          .init(color: .white.opacity(lower), location: 1),
        ], startPoint: .top, endPoint: .bottom)
    }

    private var opaquePart: CGFloat {
      guard presentation.frame.height > 0 else { return 0 }
      return min(1, presentation.opaqueHeight / presentation.frame.height)
    }

    private var housingFadePart: CGFloat {
      guard presentation.frame.height > 0 else { return 0 }
      return Self.housingFade / presentation.frame.height
    }
  }
#endif
