import Foundation

/// One reminder to show.
public struct MovementPrompt: Hashable, Sendable {
  public let kind: MovementKind
  public let text: String

  public var systemImage: String { kind.systemImage }
}

/// Round-robin rotation over the enabled kinds, and over the wording of each kind, so two
/// consecutive reminders never look the same. Pure and deterministic: it keeps one counter.
public struct MovementRotation: Hashable, Sendable {
  public static let variants: [MovementKind: [String]] = [
    .stand: ["Stand up", "Time to stand", "On your feet"],
    .stretch: ["Stretch", "Roll your shoulders", "Stretch your neck"],
    .walk: ["Take a short walk", "Walk around a bit", "Step away for a stroll"],
    .water: ["Drink some water", "Time to hydrate", "Refill your glass"],
  ]

  public private(set) var shownCount = 0

  public init() {}

  /// Returns the next prompt for `kinds` (all kinds if empty) and advances the rotation.
  public mutating func next(kinds: [MovementKind]) -> MovementPrompt {
    let pool = kinds.isEmpty ? MovementKind.allCases : kinds
    let kind = pool[shownCount % pool.count]
    let wordings = Self.variants[kind] ?? [kind.label]
    let text = wordings[(shownCount / pool.count) % wordings.count]
    shownCount += 1
    return MovementPrompt(kind: kind, text: text)
  }
}
