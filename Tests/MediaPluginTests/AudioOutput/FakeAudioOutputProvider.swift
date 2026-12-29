import Foundation

@testable import PluginAudioOutput

/// Stands in for the system's output devices. Records calls and replays external changes.
@MainActor
final class FakeAudioOutputProvider: AudioOutputProvider {
  private(set) var state: AudioOutputState
  private(set) var readCount = 0
  /// Every `setDefaultOutput` call, including the ones that failed.
  private(set) var setCalls: [String] = []
  /// Thrown by every `setDefaultOutput` while set.
  var failure: AudioOutputError?
  private(set) var observeCount = 0
  private(set) var cancelledObservations = 0
  /// Applied while `observe` runs, like a change that lands between the first read and the
  /// subscription. Nobody is notified of it.
  var stateAtSubscription: AudioOutputState?
  private var handlers: [UUID: @MainActor () -> Void] = [:]

  init(state: AudioOutputState) {
    self.state = state
  }

  /// Observations that are neither cancelled nor released.
  var activeObservers: Int { handlers.count }

  func readState() -> AudioOutputState {
    readCount += 1
    return state
  }

  func setDefaultOutput(_ id: String) throws(AudioOutputError) {
    setCalls.append(id)
    if let failure { throw failure }
    guard state.devices.contains(where: { $0.id == id }) else { throw .deviceNotFound }
    state.defaultID = id
  }

  func observe(_ onChange: @escaping @MainActor () -> Void) -> any AudioOutputObservation {
    observeCount += 1
    let id = UUID()
    if let stateAtSubscription {
      state = stateAtSubscription
    }
    handlers[id] = onChange
    return FakeObservation { [weak self] in
      self?.cancel(id)
    }
  }

  /// Changes the devices as the user or another app would, then notifies the live observers.
  func simulateExternalChange(_ newState: AudioOutputState) {
    state = newState
    notify()
  }

  /// A notification with nothing changed, like the waveform's private aggregate device causes.
  func notify() {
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
final class FakeObservation: AudioOutputObservation {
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

extension AudioOutputDevice {
  static let speakers = AudioOutputDevice(
    id: "BuiltInSpeakerDevice", name: "MacBook Pro Speakers", transport: .builtIn)
  static let airPods = AudioOutputDevice(
    id: "AA-BB-CC-DD", name: "Ada's AirPods Pro", transport: .bluetooth)
  static let monitor = AudioOutputDevice(id: "HDMI-1", name: "LG Monitor", transport: .hdmi)
  static let dac = AudioOutputDevice(id: "usb-dac", name: "USB DAC", transport: .usb)
}

extension AudioOutputState {
  /// Speakers (default), AirPods and a monitor.
  static let typical = AudioOutputState(
    devices: [.airPods, .monitor, .speakers], defaultID: AudioOutputDevice.speakers.id)
}
