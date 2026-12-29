#if os(macOS)
  import Foundation

  /// Event-driven thermal pressure monitor backed by `ProcessInfo.processInfo.thermalState`.
  ///
  /// Uses public Foundation APIs only with zero polling. Reads `thermalState` before registering
  /// `thermalStateDidChangeNotification`, as required by `NSProcessInfo.h:503`.
  @MainActor
  final class ProcessInfoThermalStateMonitor: ThermalStateMonitoring {
    private var observer: (any NSObjectProtocol)?
    private var onChange: (@MainActor @Sendable (ThermalState) -> Void)?

    var currentState: ThermalState {
      Self.map(ProcessInfo.processInfo.thermalState)
    }

    static func map(_ state: ProcessInfo.ThermalState) -> ThermalState {
      switch state {
      case .nominal: .nominal
      case .fair: .fair
      case .serious: .serious
      case .critical: .critical
      @unknown default: .critical
      }
    }

    func start(onChange: @escaping @MainActor @Sendable (ThermalState) -> Void) {
      stop()
      // Mandatory per NSProcessInfo.h:503: access thermalState before adding the observer so
      // macOS delivers subsequent thermalStateDidChangeNotification posts.
      _ = ProcessInfo.processInfo.thermalState
      self.onChange = onChange
      observer = NotificationCenter.default.addObserver(
        forName: ProcessInfo.thermalStateDidChangeNotification,
        object: ProcessInfo.processInfo,
        queue: nil
      ) { [weak self] _ in
        Task { @MainActor [weak self] in
          guard let self, self.observer != nil else { return }
          self.onChange?(self.currentState)
        }
      }
    }

    func stop() {
      if let observer {
        NotificationCenter.default.removeObserver(observer)
        self.observer = nil
      }
      onChange = nil
    }

    isolated deinit {
      if let observer {
        NotificationCenter.default.removeObserver(observer)
      }
    }
  }
#endif
