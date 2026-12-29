import Foundation
import NotchPluginSDK

/// Decides whether the global pointer-movement event monitor needs to be attached.
///
/// In `clickOnly` + `.compact` mode, hover cannot open the notch and the click target panel
/// handles expansion directly, so the global `.mouseMoved` monitor can stay detached.
enum GlobalMovementMonitorPolicy {
  static func shouldMonitor(
    hasPresentation: Bool,
    opensOnHover: Bool,
    mode: NotchHostModel.Mode
  ) -> Bool {
    hasPresentation && (opensOnHover || mode != .compact)
  }
}

/// Opens and closes the notch as the pointer comes and goes.
///
/// The window layer calls `refresh(zones:configuration:mode:)` with cached state whenever something
/// may have changed. The controller then samples the pointer itself, so it does not matter which
/// event caused the call, or how many did.
@MainActor
final class HoverController {
  struct Pointer {
    var location: CGPoint
    /// See `HoverStateMachine.Input.isInteracting`.
    var isInteracting = false
  }

  private let hub: NotchHub
  private let clock: NotchClock
  private let samplePointer: @MainActor () -> Pointer
  private var machine: HoverStateMachine
  private var timer: Task<Void, Never>?
  private var timerDeadline: TimeInterval?

  init(hub: NotchHub, clock: NotchClock = .suspending, pointer: @escaping @MainActor () -> Pointer)
  {
    self.hub = hub
    self.clock = clock
    samplePointer = pointer
    machine = HoverStateMachine(configuration: hub.hoverConfiguration)
  }

  isolated deinit {
    timer?.cancel()
  }

  func refresh() {
    refresh(
      zones: hub.hoverZones,
      configuration: hub.hoverConfiguration,
      mode: hub.host.mode
    )
  }

  func refresh(
    zones: HoverZones?,
    configuration: HoverStateMachine.Configuration,
    mode: NotchHostModel.Mode
  ) {
    guard let zones else {
      stop(configuration: configuration)
      return
    }
    let pointer = samplePointer()
    machine.configuration = configuration
    let input = HoverStateMachine.Input(
      mode: mode,
      pointer: pointer.location,
      zones: zones,
      isInteracting: pointer.isInteracting
    )
    switch machine.update(input, at: clock.uptime()) {
    case .open: hub.host.expand()
    case .close: hub.host.pointerExited()
    case nil: break
    }
    schedule(machine.deadline)
  }

  func stop() {
    stop(configuration: hub.hoverConfiguration)
  }

  func stop(configuration: HoverStateMachine.Configuration) {
    schedule(nil)
    machine = HoverStateMachine(configuration: configuration)
  }

  private func schedule(_ deadline: TimeInterval?) {
    guard deadline != timerDeadline else { return }
    timer?.cancel()
    timer = nil
    timerDeadline = deadline
    guard let deadline else { return }
    let delay = max(0, deadline - clock.uptime())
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
