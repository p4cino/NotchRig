import Foundation

/// Which display hosts the notch.
public enum DisplayPolicy: Hashable, Codable, Sendable {
  case followActiveDisplay
  case builtInDisplay
  case primaryDisplay
  case pinned(String)

  private enum CodingKeys: String, CodingKey {
    case pinned
  }

  public init(from decoder: any Decoder) throws {
    if let single = try? decoder.singleValueContainer(),
      let raw = try? single.decode(String.self)
    {
      switch raw {
      case "followActiveDisplay":
        self = .followActiveDisplay
      case "builtInDisplay":
        self = .builtInDisplay
      case "primaryDisplay":
        self = .primaryDisplay
      default:
        throw DecodingError.dataCorruptedError(
          in: single,
          debugDescription: "Unknown DisplayPolicy value: \(raw)"
        )
      }
      return
    }

    let container = try decoder.container(keyedBy: CodingKeys.self)
    let rawID = try container.decode(String.self, forKey: .pinned)
    let trimmed = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      throw DecodingError.dataCorruptedError(
        forKey: .pinned,
        in: container,
        debugDescription: "Pinned display ID must not be empty"
      )
    }
    self = .pinned(trimmed)
  }

  public func encode(to encoder: any Encoder) throws {
    switch self {
    case .followActiveDisplay:
      var container = encoder.singleValueContainer()
      try container.encode("followActiveDisplay")
    case .builtInDisplay:
      var container = encoder.singleValueContainer()
      try container.encode("builtInDisplay")
    case .primaryDisplay:
      var container = encoder.singleValueContainer()
      try container.encode("primaryDisplay")
    case .pinned(let displayID):
      var container = encoder.container(keyedBy: CodingKeys.self)
      try container.encode(displayID, forKey: .pinned)
    }
  }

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
    case .pinned(let displayID):
      return displays.first { $0.stableID == displayID } ?? primary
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
  func containsBoundaryPointer(_ point: CGPoint) -> Bool {
    point.x >= minX && point.x <= maxX && point.y >= minY && point.y <= maxY
  }
}
