#if os(macOS)
  import SwiftUI

  /// Outline of the notch: continuous corners at the bottom and, where it hangs from the top edge,
  /// concave ears that blend it into the bezel.
  ///
  /// The ears are part of the rectangle, so the body is narrower by one `earRadius` on each side.
  struct NotchShape: Shape {
    var earRadius: CGFloat
    var topRadius: CGFloat
    var bottomRadius: CGFloat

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

    func path(in rect: CGRect) -> Path {
      guard rect.width > 0, rect.height > 0 else { return Path() }
      // A spring overshoots, so any radius can briefly be negative.
      let ear = min(max(0, earRadius), rect.width / 2, rect.height)
      let body = rect.insetBy(dx: ear, dy: 0)
      let maxCorner = min(body.width, body.height) / 2
      let (top, bottom) = (
        min(max(0, topRadius), maxCorner), min(max(0, bottomRadius), maxCorner)
      )
      let bodyPath = UnevenRoundedRectangle(
        topLeadingRadius: top, bottomLeadingRadius: bottom,
        bottomTrailingRadius: bottom, topTrailingRadius: top, style: .continuous
      ).path(in: body)
      guard ear > 0 else { return bodyPath }
      let overlap = min(1, body.width / 2)
      return
        bodyPath
        .union(earPath(corner: CGPoint(x: body.minX, y: body.minY), width: -ear, overlap: overlap))
        .union(earPath(corner: CGPoint(x: body.maxX, y: body.minY), width: ear, overlap: overlap))
    }

    /// - Parameter width: Negative for the left ear.
    private func earPath(corner: CGPoint, width: CGFloat, overlap: CGFloat) -> Path {
      // Reaches into the body, so that the union leaves no seam between them.
      let inner = corner.x - width.sign.unit * overlap
      return Path { path in
        path.move(to: CGPoint(x: corner.x + width, y: corner.y))
        path.addQuadCurve(
          to: CGPoint(x: corner.x, y: corner.y + abs(width)), control: corner)
        path.addLine(to: CGPoint(x: inner, y: corner.y + abs(width)))
        path.addLine(to: CGPoint(x: inner, y: corner.y))
        path.closeSubpath()
      }
    }
  }

  extension FloatingPointSign {
    fileprivate var unit: CGFloat { self == .minus ? -1 : 1 }
  }

  /// Material of the notch: opaque black, or black that clears into Liquid Glass towards the bottom.
  struct NotchBackground: View {
    let presentation: NotchPresentation

    var body: some View {
      let shape = NotchShape(presentation)
      let isGlass = presentation.surface == .glass
      ZStack {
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
          .shadow(color: .black.opacity(presentation.hasHighlight ? 0.4 : 0), radius: 14, y: 6)
          .opacity(isGlass ? 0 : 1)
        // Clipping hides the outer half of the line, which leaves a one-point inner stroke.
        shape
          .stroke(highlight, lineWidth: 2)
          .clipShape(shape)
          .opacity(presentation.hasHighlight ? 1 : 0)
      }
      .padding(.horizontal, -presentation.earRadius)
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
