import Foundation

/// Where the pointer opens the notch and where it keeps it open, in global coordinates.
///
/// Both are derived from the display, never from the window's current frame, so an animation cannot
/// move them from under the pointer. `retention` contains `activation`: the position that opened the
/// notch can never be the one that closes it.
public struct HoverZones: Hashable, Sendable {
  public let activation: CGRect
  public let retention: CGRect
}

/// Decides when hovering opens and closes the notch.
///
/// It is level-triggered: every update looks at where the pointer *is*, not at enter and exit events.
/// Duplicate, missing or spurious events therefore cannot change the outcome. The caller supplies the
/// time and calls again at `deadline`.
public struct HoverStateMachine: Sendable {
  public enum Timing {
    /// How long the pointer must rest on the collapsed notch before it opens.
    public static let enterDwell: TimeInterval = 0.09
    /// How long the pointer may be away from the expanded notch before it closes.
    public static let exitGrace: TimeInterval = 0.3
    /// Time in which the open and close springs settle.
    public static let animation: TimeInterval = 0.4
  }

  public struct Input: Sendable {
    public var mode: NotchHostModel.Mode
    public var pointer: CGPoint
    public var zones: HoverZones
    /// A mouse button is down (which covers every drag), or a menu or popover is open.
    public var isInteracting: Bool

    public init(
      mode: NotchHostModel.Mode,
      pointer: CGPoint,
      zones: HoverZones,
      isInteracting: Bool = false
    ) {
      self.mode = mode
      self.pointer = pointer
      self.zones = zones
      self.isInteracting = isInteracting
    }
  }

  public enum Action: Hashable, Sendable {
    case open
    case close
  }

  private enum Phase {
    case resting
    /// The dwell or the grace period is running.
    case pending(until: TimeInterval)
    /// The notch was closed by something else while the pointer may still be on it. It must leave
    /// first, or the notch would open again right after the user dismissed it.
    case blocked
  }

  /// When to call `update` again even if the pointer does not move, or `nil` if there is no need.
  public private(set) var deadline: TimeInterval?

  private var mode = NotchHostModel.Mode.compact
  private var phase = Phase.resting
  private var settlesAt: TimeInterval = 0

  public init() {}

  /// Returns what must happen now. The caller must apply it before the next update.
  public mutating func update(_ input: Input, at now: TimeInterval) -> Action? {
    if mode != input.mode {
      changeMode(to: input.mode, phase: input.mode == .compact ? .blocked : .resting, at: now)
    }
    switch input.mode {
    case .compact:
      return updateCompact(input, at: now)
    case .expanded:
      return updateExpanded(input, at: now)
    case .commandPalette:
      rest()
      return nil
    }
  }

  private mutating func updateCompact(_ input: Input, at now: TimeInterval) -> Action? {
    guard input.zones.activation.containsBoundaryPointer(input.pointer) else {
      rest()
      return nil
    }
    if case .blocked = phase { return nil }
    guard !input.isInteracting else {
      rest()
      return nil
    }
    guard isDue(startingWith: now + Timing.enterDwell, at: now) else { return nil }
    changeMode(to: .expanded, phase: .resting, at: now)
    return .open
  }

  private mutating func updateExpanded(_ input: Input, at now: TimeInterval) -> Action? {
    guard !input.zones.retention.containsBoundaryPointer(input.pointer) else {
      rest()
      return nil
    }
    guard !input.isInteracting else {
      // The end of a drag that belongs to another app is not always reported, so look again.
      let recheck = deadline.flatMap { $0 > now ? $0 : nil } ?? now + Timing.exitGrace
      phase = .resting
      deadline = recheck
      return nil
    }
    guard isDue(startingWith: max(now + Timing.exitGrace, settlesAt), at: now) else { return nil }
    changeMode(to: .compact, phase: .resting, at: now)
    return .close
  }

  /// Starts the wait unless it is already running, and returns whether it is over.
  private mutating func isDue(startingWith end: TimeInterval, at now: TimeInterval) -> Bool {
    if case .pending(let until) = phase {
      return now >= until
    }
    phase = .pending(until: end)
    deadline = end
    return false
  }

  private mutating func rest() {
    phase = .resting
    deadline = nil
  }

  private mutating func changeMode(
    to newMode: NotchHostModel.Mode,
    phase newPhase: Phase,
    at now: TimeInterval
  ) {
    mode = newMode
    phase = newPhase
    settlesAt = now + Timing.animation
    deadline = nil
  }
}
