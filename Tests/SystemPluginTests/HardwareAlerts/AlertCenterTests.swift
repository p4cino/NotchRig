import Foundation
import Testing

@testable import PluginHardwareAlerts

struct HardwareAlertsAlertCenterTests {
  private let start = Date(timeIntervalSinceReferenceDate: 0)
  private let cooldown: TimeInterval = 600

  private func alert(
    _ key: AlertKey = .usb(model: "1:2"), connection: UInt64 = 1, at offset: TimeInterval = 0
  ) -> HardwareAlert {
    HardwareAlert(
      key: key, connection: connection, raisedAt: start.addingTimeInterval(offset),
      title: "Device", pillText: "USB 480 Mb/s", message: "Slow.", systemImage: "cable.connector")
  }

  private func center() -> AlertCenter {
    AlertCenter(cooldown: cooldown)
  }

  @Test func arrivalShowsAnAlert() {
    var center = center()
    let result1 = center.raise(alert())
    #expect(result1 == .shown)
    #expect(center.active.map(\.key) == [.usb(model: "1:2")])
  }

  @Test func duplicateEventsOnOneConnectionAreDeduped() {
    var center = center()
    center.raise(alert())
    for second in 1...5 {
      let result2 = center.raise(alert(at: Double(second)))
      #expect(result2 == .alreadyActive)
    }
    #expect(center.active.count == 1)
    #expect(center.suppressedCount == 0)
  }

  @Test func removalEndsTheAlert() {
    var center = center()
    center.raise(alert(connection: 7))
    center.connectionEnded(kind: .usb, connection: 7)
    #expect(center.active.isEmpty)
  }

  @Test func removingAnotherConnectionKeepsTheAlert() {
    var center = center()
    center.raise(alert(connection: 7))
    center.connectionEnded(kind: .usb, connection: 8)
    center.connectionEnded(kind: .charger, connection: 7)
    #expect(center.active.count == 1)
  }

  @Test func replugWithinCooldownIsSilent() {
    var center = center()
    center.raise(alert(connection: 1, at: 0))
    center.connectionEnded(kind: .usb, connection: 1)
    let result3 = center.raise(alert(connection: 2, at: 30))
    #expect(result3 == .coolingDown)
    #expect(center.active.isEmpty)
    #expect(center.suppressedCount == 1)
  }

  @Test func replugAfterCooldownAlertsAgain() {
    var center = center()
    center.raise(alert(connection: 1, at: 0))
    center.connectionEnded(kind: .usb, connection: 1)
    let result4 = center.raise(alert(connection: 2, at: cooldown - 1))
    #expect(result4 == .coolingDown)
    let result5 = center.raise(alert(connection: 3, at: cooldown))
    #expect(result5 == .shown)
    #expect(center.active.map(\.connection) == [3])
  }

  @Test func cooldownRunsFromTheLastShownAlertNotFromSuppressedOnes() {
    var center = center()
    center.raise(alert(connection: 1, at: 0))
    center.connectionEnded(kind: .usb, connection: 1)
    let result6 = center.raise(alert(connection: 2, at: 400))
    #expect(result6 == .coolingDown)
    center.connectionEnded(kind: .usb, connection: 2)
    let result7 = center.raise(alert(connection: 3, at: 601))
    #expect(result7 == .shown)
  }

  @Test func flappingTwentyTimesWithinTheCooldownAlertsExactlyOnce() {
    var center = center()
    var shown = 0
    for cycle in 0..<20 {
      let connection = UInt64(cycle + 1)
      let offset = Double(cycle) * 20
      if center.raise(alert(connection: connection, at: offset)) == .shown { shown += 1 }
      if cycle == 0 {
        // A duplicate event on the same connection changes nothing either.
        center.raise(alert(connection: connection, at: offset + 1))
      }
      center.connectionEnded(kind: .usb, connection: connection)
    }
    #expect(shown == 1)
    #expect(center.active.isEmpty)
    #expect(center.suppressedCount == 19)
  }

  @Test func dismissRemovesTheAlertAndIgnoresTheRestOfTheConnection() {
    var center = center()
    center.raise(alert(connection: 1, at: 0))
    let removed = center.dismiss(.usb(model: "1:2"))
    #expect(removed?.connection == 1)
    #expect(center.active.isEmpty)
    let result8 = center.raise(alert(connection: 1, at: 5))
    #expect(result8 == .dismissed)
    #expect(center.active.isEmpty)
  }

  @Test func dismissThenReplugStaysSilentUntilTheCooldownPasses() {
    var center = center()
    center.raise(alert(connection: 1, at: 0))
    center.dismiss(.usb(model: "1:2"))
    center.connectionEnded(kind: .usb, connection: 1)
    let result9 = center.raise(alert(connection: 2, at: 60))
    #expect(result9 == .coolingDown)
    let result10 = center.raise(alert(connection: 3, at: cooldown + 1))
    #expect(result10 == .shown)
  }

  @Test func dismissingTwiceOrAnUnknownKeyDoesNothing() {
    var center = center()
    let result11 = center.dismiss(.charger)
    #expect(result11 == nil)
    center.raise(alert())
    let result12 = center.dismiss(.usb(model: "1:2"))
    #expect(result12 != nil)
    let result13 = center.dismiss(.usb(model: "1:2"))
    #expect(result13 == nil)
  }

  @Test func twoDevicesAreIndependent() {
    var center = center()
    let first = AlertKey.usb(model: "1:2")
    let second = AlertKey.usb(model: "3:4")
    let result14 = center.raise(alert(first, connection: 1))
    #expect(result14 == .shown)
    let result15 = center.raise(alert(second, connection: 2, at: 1))
    #expect(result15 == .shown)
    #expect(center.active.map(\.key) == [first, second])

    center.dismiss(first)
    #expect(center.active.map(\.key) == [second])
    center.connectionEnded(kind: .usb, connection: 2)
    #expect(center.active.isEmpty)
    // The second device alerted on its own: its cooldown did not start the first's.
    let result16 = center.raise(alert(second, connection: 3, at: 10))
    #expect(result16 == .coolingDown)
  }

  @Test func chargerAndUSBDoNotShareKeysOrConnections() {
    var center = center()
    center.raise(alert(.charger, connection: 1))
    center.raise(alert(.usb(model: "1:2"), connection: 1, at: 1))
    #expect(center.active.count == 2)
    center.connectionEnded(kind: .charger, connection: 1)
    #expect(center.active.map(\.key) == [.usb(model: "1:2")])
  }

  @Test func resolveEndsOnlyTheAlertAndKeepsTheCooldown() {
    var center = center()
    center.raise(alert(.charger, connection: 1, at: 0))
    let result17 = center.resolve(.charger)
    #expect(result17)
    let result18 = center.resolve(.charger)
    #expect(!result18)
    #expect(center.active.isEmpty)
    let result19 = center.raise(alert(.charger, connection: 1, at: 30))
    #expect(result19 == .coolingDown)
  }

  @Test func clearEndsEveryAlertOfOneKind() {
    var center = center()
    center.raise(alert(.charger, connection: 1))
    center.raise(alert(.usb(model: "1:2"), connection: 1))
    center.raise(alert(.usb(model: "3:4"), connection: 2))
    center.clear(kind: .usb)
    #expect(center.active.map(\.key) == [.charger])
  }

  @Test func dismissAllReturnsWhatItRemoved() {
    var center = center()
    center.raise(alert(.charger, connection: 1))
    center.raise(alert(.usb(model: "1:2"), connection: 5))
    let removed = center.dismissAll()
    #expect(removed.count == 2)
    #expect(center.active.isEmpty)
    let result20 = center.dismissAll()
    #expect(result20.isEmpty)
  }

  @Test func aClockThatMovedBackDoesNotSilenceAlertsForHours() {
    var center = center()
    center.raise(alert(connection: 1, at: 10_000))
    center.connectionEnded(kind: .usb, connection: 1)
    let result21 = center.raise(alert(connection: 2, at: 0))
    #expect(result21 == .shown)
  }

  @Test func changingTheCooldownAppliesToLaterRaises() {
    var center = center()
    center.raise(alert(connection: 1, at: 0))
    center.connectionEnded(kind: .usb, connection: 1)
    center.cooldown = 30
    let result22 = center.raise(alert(connection: 2, at: 31))
    #expect(result22 == .shown)
  }

  @Test func outcomeDoesNotChangeState() {
    var center = center()
    #expect(center.outcome(for: .charger, connection: 1, now: start) == .shown)
    #expect(center.active.isEmpty)
    center.raise(alert(.charger, connection: 1))
    #expect(center.outcome(for: .charger, connection: 1, now: start) == .alreadyActive)
    #expect(center.suppressedCount == 0)
  }
}
