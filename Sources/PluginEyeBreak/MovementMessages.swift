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
  public static var variants: [MovementKind: [String]] {
    [
      .stand: [
        L10n.string("Stand up"), L10n.string("Time to stand"), L10n.string("On your feet"),
      ],
      .stretch: [
        L10n.string("Stretch"), L10n.string("Roll your shoulders"),
        L10n.string("Stretch your neck"),
      ],
      .walk: [
        L10n.string("Take a short walk"), L10n.string("Walk around a bit"),
        L10n.string("Step away for a stroll"),
      ],
      .water: [
        L10n.string("Drink some water"), L10n.string("Time to hydrate"),
        L10n.string("Refill your glass"),
      ],
    ]
  }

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
