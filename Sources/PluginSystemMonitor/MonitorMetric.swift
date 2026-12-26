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
    case .cpu: "CPU"
    case .memory: "Memory"
    case .gpu: "GPU"
    case .network: "Network"
    case .disk: "Disk"
    }
  }

  /// Short label for the Live Activity.
  var shortTitle: String {
    switch self {
    case .memory: "RAM"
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
