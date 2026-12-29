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

  /// Material of the notch: opaque black, or black that clears into Liquid Glass towards the bottom.
  struct NotchBackground: View {
    let presentation: NotchPresentation

    var body: some View {
      let shape = NotchShape(presentation)
      let isGlass = presentation.surface == .glass
      ZStack {
        if !isGlass && presentation.hasHighlight {
          RoundedRectangle(cornerRadius: max(0, presentation.cornerRadius), style: .continuous)
            .fill(.black)
            .padding(.horizontal, max(0, presentation.earRadius))
            .shadow(color: .black.opacity(0.4), radius: 14, y: 6)
            .transition(.opacity)
        }
        if isGlass {
          Color.clear
            .glassEffect(.regular.tint(.black.opacity(0.3)), in: shape)
            .transition(.opacity)
        }
        shape
          .fill(obsidian)
          .opacity(isGlass ? 1 : 0)
        shape
          .fill(.black)
          .opacity(isGlass ? 0 : 1)
        shape
          .strokeBorder(highlight, lineWidth: 1)
          .opacity(presentation.hasHighlight ? 1 : 0)
      }
    }

    private var obsidian: LinearGradient {
      LinearGradient(
        stops: [
          .init(color: .black.opacity(presentation.opaqueHeight > 0 ? 1 : 0.7), location: 0),
          .init(
            color: .black.opacity(presentation.opaqueHeight > 0 ? 1 : 0.7), location: opaquePart),
          .init(color: .black.opacity(0.55), location: 1),
        ], startPoint: .top, endPoint: .bottom)
    }

    /// Fades in below the bezel: a line along the camera housing would reveal its outline.
    private var highlight: LinearGradient {
      let top = Color.white.opacity(presentation.roundsTopCorners ? 0.1 : 0)
      return LinearGradient(
        stops: [
          .init(color: top, location: 0),
          .init(color: top, location: opaquePart),
          .init(color: .white.opacity(0.1), location: min(1, opaquePart + 0.2)),
        ], startPoint: .top, endPoint: .bottom)
    }

    private var opaquePart: CGFloat {
      guard presentation.frame.height > 0 else { return 0 }
      return min(1, presentation.opaqueHeight / presentation.frame.height)
    }
  }
#endif
