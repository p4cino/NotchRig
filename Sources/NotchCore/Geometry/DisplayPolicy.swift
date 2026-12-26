import Foundation

/// Which display hosts the notch.
public enum DisplayPolicy: String, CaseIterable, Codable, Sendable {
  case followActiveDisplay
  case builtInDisplay
  case primaryDisplay

  /// Picks the host display. Falls back to the primary display when the preferred one is
  /// missing, for example with the lid closed. Returns `nil` only if `displays` is empty.
  public func display(among displays: [DisplayMetrics], pointer: CGPoint) -> DisplayMetrics? {
    let primary = displays.first { $0.frame.origin == .zero } ?? displays.first
    switch self {
    case .followActiveDisplay:
      return displays.first { $0.frame.containsPointer(pointer) }
        ?? displays.first { $0.frame.containsBoundaryPointer(pointer) }
        ?? primary
    case .builtInDisplay:
      return displays.first(where: \.isBuiltIn) ?? primary
    case .primaryDisplay:
      return primary
    }
  }
}

extension CGRect {
  /// Unlike `contains(_:)`, includes the top edge and excludes the bottom one: a pointer resting
  /// against the top of a display reports `y == maxY`, which is exactly where the notch is.
  fileprivate func containsPointer(_ point: CGPoint) -> Bool {
    point.x >= minX && point.x < maxX && point.y > minY && point.y <= maxY
  }

  /// Includes every edge so a pointer resting on the outer bottom or right border of a secondary
  /// display still matches that display instead of falling back to the primary one.
  fileprivate func containsBoundaryPointer(_ point: CGPoint) -> Bool {
    point.x >= minX && point.x <= maxX && point.y >= minY && point.y <= maxY
  }
}
