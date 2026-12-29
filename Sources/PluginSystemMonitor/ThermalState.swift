/// Coarse system thermal pressure levels reported by the operating system.
///
/// Represents qualitative OS pressure only — never die temperature (`°C`) or fan RPM.
enum ThermalState: Int, CaseIterable, Comparable, Hashable, Sendable {
  case nominal = 0
  case fair = 1
  case serious = 2
  case critical = 3

  var label: String {
    switch self {
    case .nominal: "Nominal"
    case .fair: "Fair"
    case .serious: "Serious"
    case .critical: "Critical"
    }
  }

  var systemImage: String {
    switch self {
    case .nominal, .fair: "thermometer.medium"
    case .serious, .critical: "thermometer.high"
    }
  }

  var isElevated: Bool {
    self >= .serious
  }

  static func < (lhs: Self, rhs: Self) -> Bool {
    lhs.rawValue < rhs.rawValue
  }
}

/// Event-driven source of system thermal pressure changes.
@MainActor
protocol ThermalStateMonitoring: AnyObject {
  var currentState: ThermalState { get }
  func start(onChange: @escaping @MainActor @Sendable (ThermalState) -> Void)
  func stop()
}

/// Cross-platform no-op monitor used on non-macOS builds and as a safe test default.
@MainActor
final class StaticThermalStateMonitor: ThermalStateMonitoring {
  var currentState: ThermalState { .nominal }

  func start(onChange: @escaping @MainActor @Sendable (ThermalState) -> Void) {}

  func stop() {}
}
