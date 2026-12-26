import Foundation

/// Opens and closes the notch as the pointer comes and goes.
///
/// The window layer calls `refresh()` whenever something may have changed. The controller then samples
/// the pointer itself, so it does not matter which event caused the call, or how many did.
@MainActor
final class HoverController {
  struct Pointer {
    var location: CGPoint
    /// See `HoverStateMachine.Input.isInteracting`.
    var isInteracting = false
  }

  struct Clock {
    let now: @MainActor () -> TimeInterval
    let sleep: @MainActor (TimeInterval) async throws -> Void

    static let system = Self(
      now: { ProcessInfo.processInfo.systemUptime },
      sleep: { try await Task.sleep(for: .seconds($0), clock: .suspending) }
    )
  }

  private let hub: NotchHub
  private let clock: Clock
  private let samplePointer: @MainActor () -> Pointer
  private var machine: HoverStateMachine
  private var timer: Task<Void, Never>?
  private var timerDeadline: TimeInterval?

  init(hub: NotchHub, clock: Clock = .system, pointer: @escaping @MainActor () -> Pointer) {
    self.hub = hub
    self.clock = clock
    samplePointer = pointer
    machine = HoverStateMachine(configuration: hub.hoverConfiguration)
  }

  isolated deinit {
    timer?.cancel()
  }

  func refresh() {
    guard let zones = hub.hoverZones else {
      stop()
      return
    }
    let pointer = samplePointer()
    machine.configuration = hub.hoverConfiguration
    let input = HoverStateMachine.Input(
      mode: hub.host.mode,
      pointer: pointer.location,
      zones: zones,
      isInteracting: pointer.isInteracting
    )
    switch machine.update(input, at: clock.now()) {
    case .open: hub.host.expand()
    case .close: hub.host.pointerExited()
    case nil: break
    }
    schedule(machine.deadline)
  }

  func stop() {
    schedule(nil)
    machine = HoverStateMachine(configuration: hub.hoverConfiguration)
  }

  private func schedule(_ deadline: TimeInterval?) {
    guard deadline != timerDeadline else { return }
    timer?.cancel()
    timer = nil
    timerDeadline = deadline
    guard let deadline else { return }
    let delay = max(0, deadline - clock.now())
    timer = Task { [weak self, clock] in
      do {
        try await clock.sleep(delay)
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
      self?.timerFired()
    }
  }

  private func timerFired() {
    timer = nil
    timerDeadline = nil
    refresh()
  }
}
