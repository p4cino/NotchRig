import Foundation
import NotchTestSupport
import Testing

@testable import NotchCore

struct HoverStateMachineTests {
  private typealias Timing = HoverStateMachine.Timing

  private static let zones = NotchGeometry(display: .macBook).hoverZones(hasActivities: false)
  private static let housing = CGPoint(x: 756, y: 970)
  /// Inside the expanded notch only, far from the camera housing.
  private static let content = CGPoint(x: 500, y: 800)
  private static let desktop = CGPoint(x: 100, y: 100)

  private var machine = HoverStateMachine()
  private var mode = NotchHostModel.Mode.compact
  private var now: TimeInterval = 1000
  private var actions: [HoverStateMachine.Action] = []

  /// Applies the action, as the host does.
  private mutating func move(
    to pointer: CGPoint, after delay: TimeInterval = 0, isInteracting: Bool = false
  ) {
    now += delay
    let input = HoverStateMachine.Input(
      mode: mode, pointer: pointer, zones: Self.zones, isInteracting: isInteracting)
    guard let action = machine.update(input, at: now) else { return }
    actions.append(action)
    mode = action == .open ? .expanded : .compact
  }

  private mutating func open() {
    move(to: Self.housing)
    move(to: Self.housing, after: Timing.enterDwell)
    move(to: Self.housing, after: Timing.animation)
    actions = []
  }

  // MARK: Opening

  @Test mutating func opensOnceAfterDwell() {
    move(to: Self.housing)
    #expect(actions.isEmpty)
    #expect(machine.deadline == now + Timing.enterDwell)
    move(to: Self.housing, after: Timing.enterDwell / 2)
    #expect(actions.isEmpty)
    move(to: Self.housing, after: Timing.enterDwell / 2 + 0.001)
    #expect(actions == [.open])
    #expect(machine.deadline == nil)
  }

  @Test mutating func passingOverDoesNotOpen() {
    move(to: Self.housing)
    move(to: Self.desktop, after: Timing.enterDwell / 2)
    #expect(machine.deadline == nil)
    move(to: Self.housing, after: 1)
    move(to: Self.desktop, after: Timing.enterDwell / 2)
    #expect(actions.isEmpty)
  }

  @Test mutating func jitterOnTheEdgeNeverOpens() {
    for _ in 0..<1000 {
      move(to: Self.housing, after: 0.008)
      move(to: Self.desktop, after: 0.008)
    }
    #expect(actions.isEmpty)
  }

  @Test mutating func draggingSomethingAcrossDoesNotOpen() {
    move(to: Self.housing, isInteracting: true)
    move(to: Self.housing, after: 5, isInteracting: true)
    #expect(actions.isEmpty)
    move(to: Self.housing)
    move(to: Self.housing, after: Timing.enterDwell)
    #expect(actions == [.open])
  }

  // MARK: Staying open

  @Test mutating func crossingTheOldBoundaryDuringTheAnimationCausesNoOscillation() {
    move(to: Self.housing)
    move(to: Self.housing, after: Timing.enterDwell)
    // The pointer runs between the camera housing and the content while the notch still grows.
    for step in 0..<1000 {
      move(to: step.isMultiple(of: 2) ? Self.content : Self.housing, after: 0.004)
    }
    #expect(actions == [.open])
  }

  @Test mutating func repeatedUpdatesAtOnePlaceChangeNothing() {
    open()
    for _ in 0..<1000 { move(to: Self.content) }
    #expect(actions.isEmpty)
    #expect(machine.deadline == nil)
  }

  @Test mutating func strayingWithinPaddingKeepsItOpen() {
    open()
    let edge = NotchGeometry(display: .macBook).expandedFrame
    move(to: CGPoint(x: edge.minX - 11, y: edge.minY - 11))
    #expect(machine.deadline == nil)
    move(to: CGPoint(x: edge.minX - 13, y: edge.midY))
    #expect(machine.deadline != nil)
  }

  @Test mutating func animationFinishesBeforeItCloses() {
    move(to: Self.housing)
    move(to: Self.housing, after: Timing.enterDwell)
    let settlesAt = now + Timing.animation
    move(to: Self.desktop, after: 0.01)
    #expect(machine.deadline == settlesAt)
    move(to: Self.desktop, after: Timing.exitGrace)
    #expect(actions == [.open])
    move(to: Self.desktop, after: Timing.animation)
    #expect(actions == [.open, .close])
  }

  @Test mutating func interactionKeepsItOpenAndIsRechecked() throws {
    open()
    move(to: Self.desktop, isInteracting: true)
    let recheck = try #require(machine.deadline)
    move(to: Self.desktop, after: 0.1, isInteracting: true)
    #expect(machine.deadline == recheck, "moving must not postpone the check")
    move(to: Self.desktop, after: 60, isInteracting: true)
    #expect(actions.isEmpty)

    // The whole grace period starts when the interaction ends.
    move(to: Self.desktop)
    #expect(machine.deadline == now + Timing.exitGrace)
    move(to: Self.desktop, after: Timing.exitGrace)
    #expect(actions == [.close])
  }

  @Test mutating func commandPaletteIgnoresThePointer() {
    open()
    mode = .commandPalette
    move(to: Self.desktop)
    move(to: Self.desktop, after: 60)
    #expect(actions.isEmpty)
    #expect(machine.deadline == nil)
  }

  // MARK: Closing

  @Test mutating func closesOnceAfterGracePeriod() {
    open()
    move(to: Self.desktop)
    #expect(machine.deadline == now + Timing.exitGrace)
    move(to: Self.desktop, after: Timing.exitGrace)
    move(to: Self.desktop, after: 60)
    #expect(actions == [.close])
  }

  @Test mutating func returningCancelsTheGracePeriod() {
    open()
    for _ in 0..<100 {
      move(to: Self.desktop, after: 0.05)
      move(to: Self.content, after: Timing.exitGrace - 0.01)
      #expect(machine.deadline == nil)
    }
    #expect(actions.isEmpty)
  }

  @Test mutating func reopensWhileStillClosing() {
    open()
    move(to: Self.desktop)
    move(to: Self.desktop, after: Timing.exitGrace)
    move(to: Self.housing, after: 0.01)
    move(to: Self.housing, after: Timing.enterDwell)
    #expect(actions == [.close, .open])
  }

  @Test mutating func dismissedNotchWaitsForThePointerToLeave() {
    open()
    mode = .compact
    move(to: Self.housing)
    move(to: Self.housing, after: 60)
    #expect(actions.isEmpty)

    move(to: Self.desktop)
    move(to: Self.housing)
    move(to: Self.housing, after: Timing.enterDwell)
    #expect(actions == [.open])
  }

  // MARK: Configuration

  @Test mutating func clickOnlyDisablesHoverOpenAndCancelsPendingDwell() {
    machine.configuration = HoverStateMachine.Configuration(
      opensOnHover: false,
      exitGrace: 0.5
    )
    move(to: Self.housing)
    move(to: Self.housing, after: 10)
    #expect(actions.isEmpty)
    #expect(machine.deadline == nil)

    // Toggling hover off mid-dwell cancels the pending open.
    machine.configuration.opensOnHover = true
    move(to: Self.housing)
    #expect(machine.deadline == now + Timing.enterDwell)
    machine.configuration.opensOnHover = false
    move(to: Self.housing, after: Timing.enterDwell)
    #expect(actions.isEmpty)
    #expect(machine.deadline == nil)

    // An expanded notch still closes on pointer exit after the configured exit grace.
    mode = .expanded
    move(to: Self.content)
    move(to: Self.desktop, after: Timing.animation)
    #expect(machine.deadline == now + 0.5)
    move(to: Self.desktop, after: 0.49)
    #expect(actions.isEmpty)
    move(to: Self.desktop, after: 0.02)
    #expect(actions == [.close])
  }

  @Test mutating func zeroEnterDwellOpensImmediatelyWithoutDeadline() {
    machine.configuration = HoverStateMachine.Configuration(enterDwell: 0)
    move(to: Self.housing)
    #expect(actions == [.open])
    #expect(machine.deadline == nil)
  }

  @Test mutating func customEnterDwellAndExitGraceAreRespected() {
    machine.configuration = HoverStateMachine.Configuration(
      enterDwell: 0.35,
      exitGrace: 0.6
    )
    move(to: Self.housing)
    #expect(machine.deadline == now + 0.35)
    move(to: Self.housing, after: 0.34)
    #expect(actions.isEmpty)
    move(to: Self.housing, after: 0.02)
    #expect(actions == [.open])

    move(to: Self.desktop, after: Timing.animation)
    #expect(machine.deadline == now + 0.6)
    move(to: Self.desktop, after: 0.59)
    #expect(actions == [.open])
    move(to: Self.desktop, after: 0.02)
    #expect(actions == [.open, .close])
  }

  @Test func configurationSanitizesNegativeAndNonFiniteTimings() {
    let negative = HoverStateMachine.Configuration(
      enterDwell: -0.5,
      exitGrace: -1.0,
      animation: -2.0
    )
    #expect(negative.enterDwell == 0)
    #expect(negative.exitGrace == 0)
    #expect(negative.animation == 0)

    let nonFinite = HoverStateMachine.Configuration(
      enterDwell: .nan,
      exitGrace: .infinity,
      animation: -.infinity
    )
    #expect(nonFinite.enterDwell == Timing.enterDwell)
    #expect(nonFinite.exitGrace == Timing.exitGrace)
    #expect(nonFinite.animation == Timing.animation)
  }
}

struct HoverZonesTests {
  @Test func activationReachesTheTopEdgeAndSlightlyBelowTheNotch() {
    let zones = NotchGeometry(display: .macBook).hoverZones(hasActivities: false)
    #expect(zones.activation == CGRect(x: 663, y: 943, width: 185, height: 39))

    let external = DisplayMetrics.external
    let pill = NotchGeometry(display: external).hoverZones(hasActivities: false)
    #expect(pill.activation.maxY == external.frame.maxY)
  }

  @Test(arguments: [
    DisplayMetrics.macBook, .external,
    DisplayMetrics(id: 3, frame: CGRect(x: 0, y: 0, width: 300, height: 200)),
    DisplayMetrics(
      id: 4, frame: CGRect(x: 0, y: 0, width: 400, height: 300), safeAreaTop: 32,
      auxiliaryLeftWidth: 100, auxiliaryRightWidth: 100),
    DisplayMetrics(id: 5, frame: CGRect(x: 0, y: 0, width: 10, height: 2)),
  ])
  func openingPositionAlwaysKeepsTheNotchOpenAndStaysOnDisplay(display: DisplayMetrics) {
    let geometry = NotchGeometry(display: display)
    for hasActivities in [false, true] {
      let zones = geometry.hoverZones(hasActivities: hasActivities)
      #expect(display.frame.contains(zones.activation))
      #expect(display.frame.contains(zones.retention))
      #expect(zones.retention.contains(zones.activation))
    }
  }

  @Test func retentionDoesNotBleedIntoDisplayStackedAbove() {
    let zones = NotchGeometry(display: .macBook).hoverZones(hasActivities: false)
    let onUpperDisplay = CGPoint(x: 756, y: DisplayMetrics.macBook.frame.maxY + 4)
    #expect(!zones.retention.containsBoundaryPointer(onUpperDisplay))
  }

  @Test func pillRetentionCoversBottomActivityStrip() {
    let geometry = NotchGeometry(display: .external)
    let idle = geometry.hoverZones(hasActivities: false)
    let active = geometry.hoverZones(hasActivities: true)

    #expect(active.retention.contains(geometry.expandedFrame(hasActivities: true)))
    #expect(active.retention.minY < idle.retention.minY)
    #expect(active.retention.maxY == idle.retention.maxY)
  }
}
