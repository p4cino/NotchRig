import Foundation

/// When one metric counts as overloaded.
struct AlertRule: Hashable, Codable, Sendable {
  static let thresholdRange = 50...100
  static let sustainedRange = 10...600

  var isEnabled: Bool

  /// Percentage at or above which the metric counts as overloaded.
  var threshold: Int {
    didSet { threshold = Self.clamped(threshold, to: Self.thresholdRange) }
  }

  /// Seconds the metric has to stay at or above the threshold before the alert is raised.
  var sustainedSeconds: Int {
    didSet { sustainedSeconds = Self.clamped(sustainedSeconds, to: Self.sustainedRange) }
  }

  init(isEnabled: Bool, threshold: Int, sustainedSeconds: Int) {
    self.isEnabled = isEnabled
    self.threshold = Self.clamped(threshold, to: Self.thresholdRange)
    self.sustainedSeconds = Self.clamped(sustainedSeconds, to: Self.sustainedRange)
  }

  /// Only CPU is armed by default: the other alerts are opt-in so a default install stays quiet.
  static func standard(for metric: MonitorMetric) -> Self {
    Self(isEnabled: metric == .cpu, threshold: metric == .cpu ? 90 : 95, sustainedSeconds: 60)
  }

  fileprivate static func clamped(_ value: Int, to range: ClosedRange<Int>) -> Int {
    min(max(value, range.lowerBound), range.upperBound)
  }
}

/// User-adjustable behaviour of the system monitor.
struct MonitorPreferences: Hashable, Codable, Sendable {
  static let hysteresisRange = 1...30
  static let cooldownRange = 60...7200

  private var rules: [MonitorMetric: AlertRule]

  /// Points below the threshold an alerting metric must fall before the alert clears, so a value
  /// hovering around the threshold cannot flap.
  var hysteresis = 5 {
    didSet { hysteresis = AlertRule.clamped(hysteresis, to: Self.hysteresisRange) }
  }

  /// Minimum seconds between two alerts of the same metric.
  var cooldownSeconds = 600 {
    didSet { cooldownSeconds = AlertRule.clamped(cooldownSeconds, to: Self.cooldownRange) }
  }

  /// Whether serious or critical macOS thermal pressure raises a Live Activity (opt-in).
  var thermalAlertEnabled = false

  init() {
    rules = Dictionary(
      uniqueKeysWithValues: MonitorMetric.alertable.map { ($0, AlertRule.standard(for: $0)) })
  }

  /// The rule of an alertable metric; metrics without alerts (network) always report a disabled
  /// rule.
  func rule(for metric: MonitorMetric) -> AlertRule {
    rules[metric] ?? AlertRule(isEnabled: false, threshold: 90, sustainedSeconds: 60)
  }

  mutating func setRule(_ rule: AlertRule, for metric: MonitorMetric) {
    guard MonitorMetric.alertable.contains(metric) else { return }
    rules[metric] = rule
  }

  // MARK: Codable

  private enum CodingKeys: String, CodingKey {
    case rules, hysteresis, cooldownSeconds, thermalAlertEnabled
  }

  /// A stored rule whose fields may each be missing or malformed.
  private struct StoredRule: Decodable {
    enum CodingKeys: String, CodingKey {
      case isEnabled, threshold, sustainedSeconds
    }

    var isEnabled: Bool?
    var threshold: Int?
    var sustainedSeconds: Int?

    init(from decoder: any Decoder) {
      let container = try? decoder.container(keyedBy: CodingKeys.self)
      isEnabled = try? container?.decodeIfPresent(Bool.self, forKey: .isEnabled)
      threshold = try? container?.decodeIfPresent(Int.self, forKey: .threshold)
      sustainedSeconds = try? container?.decodeIfPresent(Int.self, forKey: .sustainedSeconds)
    }
  }

  /// Tolerates missing, unknown and out-of-range values from persisted preferences.
  init(from decoder: any Decoder) throws {
    self.init()
    let container = try decoder.container(keyedBy: CodingKeys.self)
    if let stored = try? container.decodeIfPresent([String: StoredRule].self, forKey: .rules) {
      for metric in MonitorMetric.alertable {
        guard let entry = stored[metric.rawValue] else { continue }
        let defaults = AlertRule.standard(for: metric)
        rules[metric] = AlertRule(
          isEnabled: entry.isEnabled ?? defaults.isEnabled,
          threshold: entry.threshold ?? defaults.threshold,
          sustainedSeconds: entry.sustainedSeconds ?? defaults.sustainedSeconds)
      }
    }
    hysteresis = AlertRule.clamped(
      (try? container.decodeIfPresent(Int.self, forKey: .hysteresis)) ?? hysteresis,
      to: Self.hysteresisRange)
    cooldownSeconds = AlertRule.clamped(
      (try? container.decodeIfPresent(Int.self, forKey: .cooldownSeconds)) ?? cooldownSeconds,
      to: Self.cooldownRange)
    thermalAlertEnabled =
      (try? container.decodeIfPresent(Bool.self, forKey: .thermalAlertEnabled)) ?? false
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(
      Dictionary(uniqueKeysWithValues: rules.map { ($0.key.rawValue, $0.value) }),
      forKey: .rules)
    try container.encode(hysteresis, forKey: .hysteresis)
    try container.encode(cooldownSeconds, forKey: .cooldownSeconds)
    try container.encode(thermalAlertEnabled, forKey: .thermalAlertEnabled)
  }
}
