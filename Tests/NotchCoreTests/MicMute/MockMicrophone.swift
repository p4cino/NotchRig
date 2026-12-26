import Foundation

@testable import PluginMicMute

/// Stands in for the default input device. Records calls and replays external changes.
@MainActor
final class MockMicrophone: MicrophoneControl {
  private(set) var state: MicrophoneState
  /// Every `setMuted` call, including the ones that failed.
  private(set) var setMutedCalls: [Bool] = []
  /// Thrown by every `setMuted` while set.
  var failure: MicrophoneError?
  private(set) var cancelledObservations = 0
  /// Applied while `observe` runs, like a change that lands between the first read and the
  /// subscription. Nobody is notified of it.
  var stateAtSubscription: MicrophoneState?
  private var handlers: [UUID: @MainActor () -> Void] = [:]

  init(state: MicrophoneState) {
    self.state = state
  }

  /// Observations that are neither cancelled nor released.
  var activeObservers: Int { handlers.count }

  func setMuted(_ isMuted: Bool) throws {
    setMutedCalls.append(isMuted)
    if let failure { throw failure }
    guard state != .unavailable else { throw MicrophoneError.unavailable }
    state = isMuted ? .muted : .live
  }

  func observe(_ onChange: @escaping @MainActor () -> Void) -> any MicrophoneObservation {
    let id = UUID()
    if let stateAtSubscription {
      state = stateAtSubscription
    }
    handlers[id] = onChange
    return MockObservation { [weak self] in
      self?.cancel(id)
    }
  }

  /// Changes the device as another app or the user would, then notifies the live observers.
  func simulateExternalChange(_ newState: MicrophoneState) {
    state = newState
    for handler in Array(handlers.values) {
      handler()
    }
  }

  private func cancel(_ id: UUID) {
    if handlers.removeValue(forKey: id) != nil {
      cancelledObservations += 1
    }
  }
}

@MainActor
final class MockObservation: MicrophoneObservation {
  private var onCancel: (@MainActor () -> Void)?

  init(onCancel: @escaping @MainActor () -> Void) {
    self.onCancel = onCancel
  }

  func cancel() {
    let action = onCancel
    onCancel = nil
    action?()
  }
}
