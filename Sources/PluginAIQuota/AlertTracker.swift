import Foundation

/// Which limit of which provider an alert belongs to.
struct AlertKey: Hashable, Codable, Sendable, Comparable {
  let provider: QuotaProviderID
  let window: String

  static func < (lhs: Self, rhs: Self) -> Bool {
    let order = QuotaProviderID.allCases
    let (left, right) = (order.firstIndex(of: lhs.provider)!, order.firstIndex(of: rhs.provider)!)
    return left == right ? lhs.window < rhs.window : left < right
  }
}

/// Decides when a limit deserves a warning. Pure, so it is tested without a clock.
///
/// A warning is **raised** the first time a window's usage reaches the threshold, and stays
/// raised, without being raised again, until usage falls `hysteresis` points below the threshold
/// or the window starts over. Only raised warnings are stored: a window below the threshold has
/// nothing to remember.
struct AlertTracker: Hashable, Sendable {
  struct State: Hashable, Codable, Sendable {
    /// Identifies the quota window the alert was raised in.
    var periodEnd: Date?
    /// The user has seen the warning. A new crossing makes it unacknowledged again.
    var isAcknowledged: Bool
  }

  /// Percentage points below the threshold that usage must fall before the alert re-arms. Without
  /// it, usage that hovers around the threshold would raise an alert on every poll.
  static let hysteresis = 5
  /// Two reset times closer than this belong to the same window. A source that reports "resets in
  /// N seconds" gives a slightly different end on every read.
  static let periodTolerance: TimeInterval = 600

  private(set) var states: [AlertKey: State] = [:]

  init() {}

  var raisedKeys: [AlertKey] { states.keys.sorted() }
  var unacknowledgedKeys: [AlertKey] { states.filter { !$0.value.isAcknowledged }.keys.sorted() }

  func isRaised(_ key: AlertKey) -> Bool { states[key] != nil }

  /// Applies one provider's current windows and returns the ids of the windows whose alert was
  /// raised just now.
  @discardableResult
  mutating func evaluate(
    provider: QuotaProviderID, windows: [QuotaWindow], threshold: Int
  ) -> [String] {
    let current = Set(windows.map(\.id))
    for key in states.keys where key.provider == provider && !current.contains(key.window) {
      states[key] = nil
    }
    var raised: [String] = []
    for window in windows {
      let key = AlertKey(provider: provider, window: window.id)
      if var state = states[key], Self.isSamePeriod(state.periodEnd, window.resetsAt) {
        if window.percent < threshold - Self.hysteresis {
          states[key] = nil
        } else {
          state.periodEnd = window.resetsAt
          states[key] = state
        }
      } else {
        // A different period starts over, whatever the previous one had raised.
        states[key] = nil
        if window.percent >= threshold {
          states[key] = State(periodEnd: window.resetsAt, isAcknowledged: false)
          raised.append(window.id)
        }
      }
    }
    return raised
  }

  /// Drops everything a provider raised, for example when the user turns it off.
  mutating func forget(provider: QuotaProviderID) {
    for key in states.keys where key.provider == provider {
      states[key] = nil
    }
  }

  mutating func acknowledgeAll() {
    for key in states.keys {
      states[key]?.isAcknowledged = true
    }
  }

  static func isSamePeriod(_ lhs: Date?, _ rhs: Date?) -> Bool {
    switch (lhs, rhs) {
    case (nil, nil): true
    case (let left?, let right?): abs(left.timeIntervalSince(right)) < periodTolerance
    default: false
    }
  }
}

extension AlertTracker: Codable {
  private struct Entry: Codable {
    var key: AlertKey
    var state: State
  }

  /// Decodes one element at a time, so a damaged or unknown entry costs only itself.
  private struct Lossy<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: any Decoder) throws {
      value = try? Value(from: decoder)
    }
  }

  init(from decoder: any Decoder) throws {
    let entries = (try? [Lossy<Entry>](from: decoder)) ?? []
    for entry in entries.compactMap(\.value) {
      states[entry.key] = entry.state
    }
  }

  func encode(to encoder: any Encoder) throws {
    try states.sorted { $0.key < $1.key }.map { Entry(key: $0.key, state: $0.value) }
      .encode(to: encoder)
  }
}
