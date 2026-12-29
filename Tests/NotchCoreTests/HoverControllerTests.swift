import Foundation
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import NotchCore

/// Runs the hover logic against the real hub with a manual clock.
@MainActor
struct HoverControllerTests {
  @MainActor
  private final class Mouse {
    var pointer = HoverController.Pointer(location: Mouse.desktop)

    static let desktop = CGPoint(x: 100, y: 100)
    static let housing = CGPoint(x: 756, y: 982)
  }

  private let hub = NotchHub(store: InMemoryStore())
  private let clock = TestClock()
  private let mouse = Mouse()
  private let controller: HoverController

  init() {
    hub.host.displays = [.macBook]
    controller = HoverController(
      hub: hub,
      clock: .init(
        // HoverController is @MainActor and invokes `uptime()` only from @MainActor methods.
        uptime: { [clock] in MainActor.assumeIsolated { clock.now.timeIntervalSinceReferenceDate }
        },
        sleep: { [clock] in try await clock.sleep($0) }),
      pointer: { [mouse] in mouse.pointer })
  }

  private func move(to location: CGPoint) {
    mouse.pointer.location = location
    controller.refresh()
  }

  @Test func restingPointerOpensAndLeavingCloses() async {
    move(to: Mouse.housing)
    #expect(hub.host.mode == .compact)
    await clock.advance(by: 0.1)
    #expect(hub.host.mode == .expanded)

    await clock.advance(by: 1)
    move(to: Mouse.desktop)
    #expect(hub.host.mode == .expanded)
    await clock.advance(by: 0.31)
    #expect(hub.host.mode == .compact)
    #expect(clock.sleeperCount == 0, "nothing may wait while the notch is idle")
  }

  @Test func spuriousCallsNeitherOscillateNorPileUpTimers() async {
    var modes: [NotchHostModel.Mode] = []
    move(to: Mouse.housing)
    for _ in 0..<200 {
      controller.refresh()
      modes.append(hub.host.mode)
      await clock.advance(by: 0.004)
      #expect(clock.sleeperCount <= 1)
    }
    let changes = zip(modes, modes.dropFirst()).count { $0 != $1 }
    #expect(changes == 1)
    #expect(hub.host.mode == .expanded)
  }

  @Test func timerReadsThePointerAgain() async {
    move(to: Mouse.housing)
    mouse.pointer.location = Mouse.desktop
    await clock.advance(by: 0.1)
    #expect(hub.host.mode == .compact)
  }

  @Test func releasedDragClosesWithoutAnotherMouseEvent() async {
    hub.host.expand()
    mouse.pointer.isInteracting = true
    move(to: Mouse.desktop)
    await clock.advance(by: 5)
    #expect(hub.host.mode == .expanded)

    mouse.pointer.isInteracting = false
    await clock.advance(by: 0.31)
    await clock.advance(by: 0.31)
    #expect(hub.host.mode == .compact)
  }

  /// A window that is resized while it opens can miss a close that follows at once, and stay
  /// expanded. The window must therefore keep its frame, and the last state must always arrive.
  @Test func quickHoverEndsCompactWithoutResizingTheWindow() async throws {
    var presentations: [NotchPresentation] = []
    let observer = PresentationObserver(hub: hub) { presentation in
      if let presentation { presentations.append(presentation) }
    }
    for _ in 0..<5 {
      hub.host.expand()
      await settle()
      hub.host.collapse()
      await settle()
      hub.host.expand()
      hub.host.collapse()
      await settle()
    }
    withExtendedLifetime(observer) {}

    let idle = try #require(presentations.first)
    #expect(presentations.count == 11)
    #expect(presentations.last == idle)
    #expect(Set(presentations.map(\.canvas)).count == 1)
    #expect(presentations.allSatisfy { $0.fileDropFrame == nil })
    for presentation in presentations {
      #expect(presentation.canvas.contains(presentation.frame))
    }
  }

  @Test func stopsWaitingWithoutADisplay() async {
    move(to: Mouse.housing)
    await settle()
    #expect(clock.sleeperCount == 1)
    hub.host.displays = []
    controller.refresh()
    await settle()
    #expect(clock.sleeperCount == 0)
  }

  @Test func stopResetsPendingDwellAndGrace() async {
    // Pending open dwell must not survive a display disconnect and fire immediately on reconnect.
    move(to: Mouse.housing)
    await settle()
    hub.host.displays = []
    controller.refresh()
    await clock.advance(by: 10)

    hub.host.displays = [.macBook]
    move(to: Mouse.housing)
    #expect(hub.host.mode == .compact)
    await clock.advance(by: 0.05)
    #expect(hub.host.mode == .compact)
    await clock.advance(by: 0.05)
    #expect(hub.host.mode == .expanded)

    // Pending close grace must also reset across stop().
    await clock.advance(by: 1)
    move(to: Mouse.desktop)
    controller.stop()
    await clock.advance(by: 10)

    controller.refresh()
    #expect(hub.host.mode == .expanded)
    await clock.advance(by: 0.41)
    #expect(hub.host.mode == .compact)
    #expect(clock.sleeperCount == 0)
  }

  @Test func deallocatingControllerCancelsPendingTimer() async {
    var temporary: HoverController? = HoverController(
      hub: hub,
      clock: .init(
        // HoverController is @MainActor and invokes `uptime()` only from @MainActor methods.
        uptime: { [clock] in MainActor.assumeIsolated { clock.now.timeIntervalSinceReferenceDate }
        },
        sleep: { [clock] in try await clock.sleep($0) }),
      pointer: { [mouse] in mouse.pointer })
    mouse.pointer.location = Mouse.housing
    temporary?.refresh()
    await settle()
    #expect(clock.sleeperCount == 1)

    temporary = nil
    await settle()
    #expect(clock.sleeperCount == 0)
  }

  @Test func quickClickDuringDwellRestartsDwell() async {
    move(to: Mouse.housing)
    await clock.advance(by: 0.05)
    mouse.pointer.isInteracting = true
    controller.refresh()
    await clock.advance(by: 0.03)
    mouse.pointer.isInteracting = false
    controller.refresh()

    await clock.advance(by: 0.02)
    #expect(hub.host.mode == .compact)
    await clock.advance(by: 0.08)
    #expect(hub.host.mode == .expanded)
  }

  @Test func clickOnlyPreventsHoverOpenButStillClosesAfterConfiguredDelay() async {
    hub.settings.values.triggerMode = .clickOnly
    hub.settings.values.hoverCloseDelay = 0.6

    move(to: Mouse.housing)
    await clock.advance(by: 5)
    #expect(hub.host.mode == .compact)
    #expect(clock.sleeperCount == 0)

    hub.host.expand()
    move(to: Mouse.desktop)
    await clock.advance(by: 0.5)
    #expect(hub.host.mode == .expanded)
    await clock.advance(by: 0.11)
    #expect(hub.host.mode == .compact)
    #expect(clock.sleeperCount == 0)
  }

  @Test func hoverDelaysFollowSettingsLive() async {
    hub.settings.values.hoverOpenDelay = 0.3
    hub.settings.values.hoverCloseDelay = 0.6

    move(to: Mouse.housing)
    await clock.advance(by: 0.2)
    #expect(hub.host.mode == .compact)
    await clock.advance(by: 0.11)
    #expect(hub.host.mode == .expanded)

    await clock.advance(by: 1)
    move(to: Mouse.desktop)
    await clock.advance(by: 0.4)
    #expect(hub.host.mode == .expanded)
    await clock.advance(by: 0.21)
    #expect(hub.host.mode == .compact)

    // Zero open delay expands immediately without scheduling a timer.
    hub.settings.values.hoverOpenDelay = 0.0
    move(to: Mouse.housing)
    #expect(hub.host.mode == .expanded)
    #expect(clock.sleeperCount == 0)
  }

  @Test func switchingToClickOnlyMidDwellCancelsOpen() async {
    hub.settings.values.hoverOpenDelay = 0.2
    move(to: Mouse.housing)
    await clock.advance(by: 0.1)
    #expect(hub.host.mode == .compact)

    hub.settings.values.triggerMode = .clickOnly
    controller.refresh()
    await clock.advance(by: 1)
    #expect(hub.host.mode == .compact)
    #expect(clock.sleeperCount == 0)
  }

  @Test func refreshWithCachedValuesDrivesTransitionsWithoutReadingHubState() async throws {
    let zones = try #require(hub.hoverZones)
    let config = HoverStateMachine.Configuration(
      opensOnHover: true, enterDwell: 0.1, exitGrace: 0.2)
    // Remove display from hub to confirm `refresh(zones:configuration:mode:)` uses the supplied
    // cached values rather than re-reading `hub.hoverZones`.
    hub.host.displays = []

    mouse.pointer.location = Mouse.housing
    controller.refresh(zones: zones, configuration: config, mode: .compact)
    #expect(hub.host.mode == .compact)
    await clock.advance(by: 0.11)
    #expect(hub.host.mode == .compact, "timer fired with no hub display so it stopped cleanly")

    hub.host.displays = [.macBook]
    mouse.pointer.location = Mouse.housing
    controller.refresh(zones: zones, configuration: config, mode: .compact)
    await clock.advance(by: 0.11)
    #expect(hub.host.mode == .expanded)

    controller.refresh(zones: nil, configuration: config, mode: .expanded)
    #expect(clock.sleeperCount == 0)
  }

  @Test func globalMovementMonitorPolicyMatchesModeAndTriggerSettings() {
    #expect(
      !GlobalMovementMonitorPolicy.shouldMonitor(
        hasPresentation: true, opensOnHover: false, mode: .compact))
    #expect(
      GlobalMovementMonitorPolicy.shouldMonitor(
        hasPresentation: true, opensOnHover: true, mode: .compact))
    #expect(
      GlobalMovementMonitorPolicy.shouldMonitor(
        hasPresentation: true, opensOnHover: false, mode: .expanded))
    #expect(
      GlobalMovementMonitorPolicy.shouldMonitor(
        hasPresentation: true, opensOnHover: false, mode: .commandPalette))

    for opensOnHover in [false, true] {
      for mode in [NotchHostModel.Mode.compact, .expanded, .commandPalette] {
        #expect(
          !GlobalMovementMonitorPolicy.shouldMonitor(
            hasPresentation: false, opensOnHover: opensOnHover, mode: mode))
      }
    }
  }

  @Test func presentationObserverTracksWindowStateAndDeduplicatesPresentationConvenience() async {
    var states: [NotchWindowState] = []
    var presentations: [NotchPresentation?] = []
    let stateObserver = PresentationObserver(hub: hub) { states.append($0) }
    let presentationObserver = PresentationObserver(hub: hub) { presentations.append($0) }

    #expect(states.count == 1)
    #expect(presentations.count == 1)

    hub.settings.values.hoverOpenDelay = 0.25
    await settle()
    #expect(states.count == 2)
    #expect(states.last?.hoverConfiguration.enterDwell == 0.25)
    #expect(presentations.count == 1, "presentation did not change")

    hub.settings.values.triggerMode = .clickOnly
    await settle()
    #expect(states.count == 3)
    #expect(states.last?.hoverConfiguration.opensOnHover == false)
    #expect(presentations.count == 1)

    hub.host.expand()
    await settle()
    #expect(states.count == 4)
    #expect(states.last?.mode == .expanded)
    #expect(presentations.count == 2)

    withExtendedLifetime((stateObserver, presentationObserver)) {}
  }
}

struct ScrollOverflowTests {
  @Test func fadesOnlySidesWithHiddenContent() {
    func sides(_ offset: CGFloat, _ content: CGFloat) -> [Bool] {
      let overflow = ScrollOverflow(offset: offset, contentWidth: content, visibleWidth: 500)
      return [overflow.leading, overflow.trailing]
    }
    #expect(sides(0, 400) == [false, false])
    #expect(sides(-10, 499) == [false, false])
    #expect(sides(0, 700) == [false, true])
    #expect(sides(100, 700) == [true, true])
    #expect(sides(200, 700) == [true, false])
  }

  @Test func estimatedTabWidthScalesWithShortNameLength() {
    #expect(ScrollOverflow.estimatedTabWidth(shortName: "") == 34)
    #expect(ScrollOverflow.estimatedTabWidth(shortName: "Music") == 34 + 5 * 7.2)
    #expect(ScrollOverflow.estimatedTabWidth(shortName: "Calendar") == 34 + 8 * 7.2)
  }

  @Test func estimatedTabBarHandlesDegenerateInputsAndFitsShortBars() {
    func sides(_ widths: [CGFloat], _ selected: Int?, _ visible: CGFloat) -> [Bool] {
      let overflow = ScrollOverflow.estimatedTabBar(
        tabWidths: widths,
        selectedIndex: selected,
        visibleWidth: visible
      )
      return [overflow.leading, overflow.trailing]
    }

    #expect(sides([], 0, 538) == [false, false])
    #expect(sides([100, 100], 0, 0) == [false, false])
    #expect(sides([100, 100], 0, -100) == [false, false])
    #expect(sides([100, 100], 0, .nan) == [false, false])
    #expect(sides([100, 100], 0, .infinity) == [false, false])
    #expect(sides([100, 120, 110], 1, 538) == [false, false])
    #expect(sides([200, 200, 138], 1, 538) == [false, false])
  }

  @Test func estimatedTabBarPlacesOverflowAroundSelectedTab() {
    let tabWidths = [
      "Home", "Files", "Notes", "Music", "Timers", "Clipboard", "Calendar", "Shortcuts",
    ].map { ScrollOverflow.estimatedTabWidth(shortName: $0) }
    func sides(_ selected: Int?) -> [Bool] {
      let overflow = ScrollOverflow.estimatedTabBar(
        tabWidths: tabWidths,
        selectedIndex: selected,
        visibleWidth: 400
      )
      return [overflow.leading, overflow.trailing]
    }

    #expect(sides(0) == [false, true])
    #expect(sides(3) == [true, true])
    #expect(sides(tabWidths.count - 1) == [true, false])
    #expect(sides(nil) == [false, true])
    #expect(sides(tabWidths.count) == [false, true])
  }
}
