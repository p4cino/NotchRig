#if os(macOS)
  import SwiftUI

  /// The outline of a history: the newest value sits at the right edge, and a history that is not
  /// full yet grows from the right, so the points keep their spacing as values arrive.
  struct SparklineShape: Shape {
    let values: [Double]
    let capacity: Int
    /// The value drawn at the top edge.
    let maxValue: Double
    /// Closes the outline down to the baseline so it can be filled.
    var isClosed = false

    func path(in rect: CGRect) -> Path {
      var path = Path()
      guard values.count > 1, capacity > 1, maxValue > 0 else { return path }
      let step = rect.width / CGFloat(capacity - 1)
      let firstSlot = capacity - values.count
      let points = values.enumerated().map { index, value in
        CGPoint(
          x: rect.minX + CGFloat(firstSlot + index) * step,
          y: rect.maxY - CGFloat(min(1, max(0, value / maxValue))) * rect.height)
      }
      path.move(to: isClosed ? CGPoint(x: points[0].x, y: rect.maxY) : points[0])
      if isClosed { path.addLine(to: points[0]) }
      for point in points.dropFirst() {
        path.addLine(to: point)
      }
      if isClosed {
        path.addLine(to: CGPoint(x: points[points.count - 1].x, y: rect.maxY))
        path.closeSubpath()
      }
      return path
    }
  }

  /// A compact line chart of a `RingBuffer`'s values.
  struct Sparkline: View {
    let values: [Double]
    let capacity: Int
    var maxValue: Double = 100
    var tint: Color = .accentColor

    var body: some View {
      ZStack {
        SparklineShape(values: values, capacity: capacity, maxValue: maxValue, isClosed: true)
          .fill(tint.opacity(0.18))
        SparklineShape(values: values, capacity: capacity, maxValue: maxValue)
          .stroke(tint, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
      }
      .background(.white.opacity(0.04), in: .rect(cornerRadius: 6))
      .clipShape(.rect(cornerRadius: 6))
    }
  }
#endif
