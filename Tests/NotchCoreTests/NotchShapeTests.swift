#if os(macOS)
  import SwiftUI
  import Testing

  @testable import NotchCore

  struct NotchShapeTests {
    private static let tolerance: CGFloat = 0.001

    @Test(arguments: [
      CGFloat(0),
      CGFloat(0.0005),
      CGFloat(0.01),
      CGFloat(6),
      CGFloat(14),
      CGFloat(-3),
      CGFloat(60),
    ])
    func producesValidFiniteBoundingBoxMatchingRect(earRadius: CGFloat) {
      let rects = [
        CGRect(x: 0, y: 0, width: 185, height: 32),
        CGRect(x: 10, y: 20, width: 280, height: 32),
        CGRect(x: 0, y: 0, width: 520, height: 220),
        CGRect(x: 0, y: 0, width: 24, height: 24),
      ]
      for rect in rects {
        let shape = NotchShape(earRadius: earRadius, topRadius: 0, bottomRadius: 24)
        let path = shape.path(in: rect)
        let bounds = path.boundingRect

        #expect(!path.isEmpty)
        #expect(!bounds.isNull)
        #expect(!bounds.isEmpty)
        #expect(!bounds.isInfinite)
        #expect(bounds.minX.isFinite && bounds.minY.isFinite)
        #expect(bounds.width.isFinite && bounds.height.isFinite)
        #expect(abs(bounds.minX - rect.minX) < Self.tolerance)
        #expect(abs(bounds.minY - rect.minY) < Self.tolerance)
        #expect(abs(bounds.width - rect.width) < Self.tolerance)
        #expect(abs(bounds.height - rect.height) < Self.tolerance)
      }
    }

    @Test(arguments: [
      CGRect.zero,
      CGRect(x: 0, y: 0, width: 0, height: 32),
      CGRect(x: 0, y: 0, width: 100, height: 0),
      CGRect(x: 0, y: 0, width: -10, height: 32),
      CGRect(x: 0, y: 0, width: 100, height: -5),
      CGRect.null,
      CGRect.infinite,
    ])
    func returnsEmptyPathForDegenerateRects(rect: CGRect) {
      for earRadius: CGFloat in [0, 6, 14] {
        let path = NotchShape(earRadius: earRadius, topRadius: 0, bottomRadius: 10).path(in: rect)
        #expect(path.isEmpty)
      }
    }

    @Test(arguments: [CGFloat(6), CGFloat(14), CGFloat(60)])
    func tracesSingleClosedSubpathWhenEarsArePresent(earRadius: CGFloat) {
      let rect = CGRect(x: 0, y: 0, width: 320, height: 80)
      let path = NotchShape(earRadius: earRadius, topRadius: 0, bottomRadius: 24).path(in: rect)

      var moveCount = 0
      var closeCount = 0
      path.cgPath.applyWithBlock { elementPointer in
        switch elementPointer.pointee.type {
        case .moveToPoint:
          moveCount += 1
        case .closeSubpath:
          closeCount += 1
        default:
          break
        }
      }

      #expect(moveCount == 1)
      #expect(closeCount == 1)
    }

    @Test func handlesExtremeCornerRadiusOvershoot() {
      let rect = CGRect(x: 0, y: 0, width: 200, height: 60)
      for bottomRadius: CGFloat in [-5, 0, 24, 200] {
        for earRadius: CGFloat in [-3, 0, 14] {
          let shape = NotchShape(
            earRadius: earRadius, topRadius: bottomRadius, bottomRadius: bottomRadius)
          let bounds = shape.path(in: rect).boundingRect

          #expect(!bounds.isNull && !bounds.isEmpty && !bounds.isInfinite)
          #expect(abs(bounds.minX - rect.minX) < Self.tolerance)
          #expect(abs(bounds.minY - rect.minY) < Self.tolerance)
          #expect(abs(bounds.width - rect.width) < Self.tolerance)
          #expect(abs(bounds.height - rect.height) < Self.tolerance)
        }
      }
    }

    @Test(arguments: [CGFloat(0), CGFloat(6), CGFloat(14)])
    func insetShapeStaysContainedInsideRect(earRadius: CGFloat) {
      let rect = CGRect(x: 0, y: 0, width: 240, height: 80)
      let shape = NotchShape(earRadius: earRadius, topRadius: 12, bottomRadius: 24).inset(by: 0.5)
      let bounds = shape.path(in: rect).boundingRect

      #expect(!bounds.isNull && !bounds.isEmpty && !bounds.isInfinite)
      #expect(bounds.minX >= rect.minX)
      #expect(bounds.minY >= rect.minY)
      #expect(bounds.maxX <= rect.maxX)
      #expect(bounds.maxY <= rect.maxY)

      let collapsed = shape.inset(by: 100).path(in: rect)
      #expect(collapsed.isEmpty)
    }
  }
#endif
