#if os(macOS)
  import AppKit
  import CallActivityCore
  import Foundation
  import Synchronization

  /// Observes screen lock/unlock, system sleep/wake, clock/time zone changes, and active call
  /// state via the shared `CallActivityCore` observer. Zero polling, zero audio capture, zero
  /// permission prompts.
  @MainActor
  final class SystemEyeBreakActivityObserver: EyeBreakActivityObserver {
    private var distributedObservers: [any NSObjectProtocol] = []
    private var workspaceObservers: [any NSObjectProtocol] = []
    private var clockObservers: [any NSObjectProtocol] = []
    private var onEvent: (@MainActor @Sendable (EyeBreakEnvironmentEvent) -> Void)?

    private let callSource = SystemCallActivitySource(includeCamera: true)
    private var callObservation: (any CallActivityObservation)?
    private var isCallActive = false
    private let generation = Mutex<UInt64>(0)

    isolated deinit {
      detach()
    }

    func attach(onEvent: @escaping @MainActor @Sendable (EyeBreakEnvironmentEvent) -> Void) {
      detach()
      self.onEvent = onEvent
      let activeGeneration = generation.withLock { value -> UInt64 in
        value &+= 1
        return value
      }

      let distributedCenter = DistributedNotificationCenter.default()
      let lockObserver = distributedCenter.addObserver(
        forName: Notification.Name("com.apple.screenIsLocked"),
        object: nil,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, self.generation.withLock({ $0 }) == activeGeneration else { return }
          self.onEvent?(.screenLocked)
        }
      }
      let unlockObserver = distributedCenter.addObserver(
        forName: Notification.Name("com.apple.screenIsUnlocked"),
        object: nil,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, self.generation.withLock({ $0 }) == activeGeneration else { return }
          self.onEvent?(.screenUnlocked)
        }
      }
      distributedObservers = [lockObserver, unlockObserver]

      let workspaceCenter = NSWorkspace.shared.notificationCenter
      let sleepObserver = workspaceCenter.addObserver(
        forName: NSWorkspace.willSleepNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, self.generation.withLock({ $0 }) == activeGeneration else { return }
          self.onEvent?(.systemWillSleep)
        }
      }
      let wakeObserver = workspaceCenter.addObserver(
        forName: NSWorkspace.didWakeNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, self.generation.withLock({ $0 }) == activeGeneration else { return }
          self.onEvent?(.systemDidWake)
        }
      }
      workspaceObservers = [sleepObserver, wakeObserver]

      // The wall clock or the time zone changed (travel, DST handling, a manual change): the
      // reminders recompute their armed date. Event-driven, no polling.
      clockObservers = [
        Notification.Name.NSSystemClockDidChange, Notification.Name.NSSystemTimeZoneDidChange,
      ].map { name in
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
          [weak self] _ in
          MainActor.assumeIsolated {
            guard let self, self.generation.withLock({ $0 }) == activeGeneration else { return }
            self.onEvent?(.clockChanged)
          }
        }
      }

      callObservation = callSource.observe { [weak self] event in
        guard let self, self.generation.withLock({ $0 }) == activeGeneration else { return }
        switch event {
        case .hardwareChanged, .systemDidWake:
          self.emitCallStateIfChanged()
        case .systemWillSleep:
          break
        }
      }
      emitCallStateIfChanged()
    }

    func detach() {
      generation.withLock { $0 &+= 1 }
      onEvent = nil

      let distributedCenter = DistributedNotificationCenter.default()
      for observer in distributedObservers {
        distributedCenter.removeObserver(observer)
      }
      distributedObservers.removeAll()

      let workspaceCenter = NSWorkspace.shared.notificationCenter
      for observer in workspaceObservers {
        workspaceCenter.removeObserver(observer)
      }
      workspaceObservers.removeAll()

      for observer in clockObservers {
        NotificationCenter.default.removeObserver(observer)
      }
      clockObservers.removeAll()

      callObservation?.cancel()
      callObservation = nil
      isCallActive = false
    }

    private func emitCallStateIfChanged() {
      let nowActive = callSource.snapshot.isActive
      guard nowActive != isCallActive else { return }
      isCallActive = nowActive
      onEvent?(nowActive ? .callStarted : .callEnded)
    }
  }
#endif
