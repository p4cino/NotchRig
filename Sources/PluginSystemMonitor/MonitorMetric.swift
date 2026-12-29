/// What the System Monitor can measure.
enum MonitorMetric: String, CaseIterable, Hashable, Codable, Sendable {
  case cpu
  case memory
  case gpu
  case network
  case disk

  /// Metrics that have a percentage value an overload alert can watch.
  static let alertable: [MonitorMetric] = [.cpu, .memory, .gpu, .disk]
}

extension MonitorMetric {
  /// Position in `allCases`, to order metrics deterministically.
  var sortOrder: Int { Self.allCases.firstIndex(of: self) ?? 0 }

  var title: String {
    switch self {
    case .cpu: L10n.string("CPU")
    case .memory: L10n.string("Memory")
    case .gpu: L10n.string("GPU")
    case .network: L10n.string("Network")
    case .disk: L10n.string("Disk")
    }
  }

  /// Short label for the Live Activity.
  var shortTitle: String {
    switch self {
    case .memory: L10n.string("RAM")
    default: title
    }
  }

  /// SF Symbol name.
  var systemImage: String {
    switch self {
    case .cpu: "cpu"
    case .memory: "memorychip"
    case .gpu: "display"
    case .network: "network"
    case .disk: "internaldrive"
    }
  }
}
