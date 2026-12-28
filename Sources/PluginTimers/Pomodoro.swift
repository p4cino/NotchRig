import Foundation

/// User-adjustable timer lengths.
struct TimersConfiguration: Hashable, Codable, Sendable {
  static let minutesRange = 1...180
  static let roundsRange = 1...12

  var focusMinutes = 25 {
    didSet { focusMinutes = Self.clamp(focusMinutes, to: Self.minutesRange) }
  }
  var shortBreakMinutes = 5 {
    didSet { shortBreakMinutes = Self.clamp(shortBreakMinutes, to: Self.minutesRange) }
  }
  var longBreakMinutes = 15 {
    didSet { longBreakMinutes = Self.clamp(longBreakMinutes, to: Self.minutesRange) }
  }
  var roundsBeforeLongBreak = 4 {
    didSet { roundsBeforeLongBreak = Self.clamp(roundsBeforeLongBreak, to: Self.roundsRange) }
  }
  /// Opt-in macOS completion notifications. Never enabled without explicit user consent.
  var notifyOnCompletion = false
  /// Plays a local system sound on completion without requiring notification permission.
  var playSoundOnCompletion = true

  init() {}

  /// Tolerates missing, unknown and out-of-range values from persisted preferences.
  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = Self()
    func read(_ key: CodingKeys, or fallback: Int, in range: ClosedRange<Int>) -> Int {
      let value = (try? container.decodeIfPresent(Int.self, forKey: key)) ?? fallback
      return Self.clamp(value, to: range)
    }
    focusMinutes = read(.focusMinutes, or: defaults.focusMinutes, in: Self.minutesRange)
    shortBreakMinutes = read(
      .shortBreakMinutes, or: defaults.shortBreakMinutes, in: Self.minutesRange)
    longBreakMinutes = read(
      .longBreakMinutes, or: defaults.longBreakMinutes, in: Self.minutesRange)
    roundsBeforeLongBreak = read(
      .roundsBeforeLongBreak, or: defaults.roundsBeforeLongBreak, in: Self.roundsRange)
    notifyOnCompletion =
      (try? container.decodeIfPresent(Bool.self, forKey: .notifyOnCompletion))
      ?? defaults.notifyOnCompletion
    playSoundOnCompletion =
      (try? container.decodeIfPresent(Bool.self, forKey: .playSoundOnCompletion))
      ?? defaults.playSoundOnCompletion
  }

  private static func clamp(_ value: Int, to range: ClosedRange<Int>) -> Int {
    min(max(value, range.lowerBound), range.upperBound)
  }
}

/// Position within a Pomodoro cycle.
enum PomodoroPhase: Hashable, Codable, Sendable {
  case focus(round: Int)
  case shortBreak(afterRound: Int)
  case longBreak

  static let first = Self.focus(round: 1)

  func next(_ configuration: TimersConfiguration) -> Self {
    switch self {
    case .focus(let round) where round >= configuration.roundsBeforeLongBreak: .longBreak
    case .focus(let round): .shortBreak(afterRound: round)
    case .shortBreak(let round): .focus(round: round + 1)
    case .longBreak: .first
    }
  }

  func duration(_ configuration: TimersConfiguration) -> TimeInterval {
    let minutes =
      switch self {
      case .focus: configuration.focusMinutes
      case .shortBreak: configuration.shortBreakMinutes
      case .longBreak: configuration.longBreakMinutes
      }
    // A zero-length phase, possible only with hand-edited preferences, would cycle endlessly.
    return TimeInterval(max(1, minutes) * 60)
  }

  /// Total duration of one complete cycle of focus rounds, short breaks and the long break.
  static func cycleDuration(_ configuration: TimersConfiguration) -> TimeInterval {
    let rounds = max(1, configuration.roundsBeforeLongBreak)
    let focus = Self.focus(round: 1).duration(configuration)
    let shortBreak = Self.shortBreak(afterRound: 1).duration(configuration)
    let longBreak = Self.longBreak.duration(configuration)
    return Double(rounds) * focus + Double(rounds - 1) * shortBreak + longBreak
  }
}
