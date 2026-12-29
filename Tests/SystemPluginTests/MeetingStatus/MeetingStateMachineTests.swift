import Foundation
import NotchTestSupport
import Testing

@testable import PluginMeetingStatus

struct MeetingStateMachineTests {
  private let t0 = Date(timeIntervalSinceReferenceDate: 1_000)
  private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }
  private let timing = MeetingStateMachine.Timing(startDelay: 3, endGrace: 8)

  @Test func idleHasNoDeadlineAndNoCall() {
    let machine = MeetingStateMachine(timing: timing)
    #expect(machine.phase == .idle)
    #expect(!machine.isInCall)
    #expect(machine.callStart == nil)
    #expect(machine.deadline == nil)
  }

  @Test func blipShorterThanStartDelayNeverBecomesACall() {
    var machine = MeetingStateMachine(timing: timing)
    #expect(machine.update(isActive: true, at: at(0)).isEmpty)
    #expect(!machine.isInCall)
    #expect(machine.deadline == at(3))
    #expect(machine.update(isActive: false, at: at(2)).isEmpty)
    #expect(machine.phase == .idle)
    #expect(machine.deadline == nil)
    // The timer that was armed for the blip finds nothing to do.
    #expect(machine.settle(at: at(3)).isEmpty)
  }

  @Test func signalThatHoldsBecomesACallStartingAtTheFirstSignal() {
    var machine = MeetingStateMachine(timing: timing)
    _ = machine.update(isActive: true, at: at(0))
    #expect(machine.settle(at: at(2.9)).isEmpty)
    #expect(machine.settle(at: at(3)) == [.callStarted(since: at(0))])
    #expect(machine.isInCall)
    #expect(machine.callStart == at(0))
    #expect(machine.deadline == nil)
  }

  @Test func gapShorterThanGraceKeepsTheCall() {
    var machine = MeetingStateMachine(timing: timing)
    _ = machine.update(isActive: true, at: at(0))
    _ = machine.settle(at: at(3))
    #expect(machine.update(isActive: false, at: at(60)).isEmpty)
    #expect(machine.isInCall)
    #expect(machine.deadline == at(68))
    #expect(machine.update(isActive: true, at: at(65)).isEmpty)
    #expect(machine.phase == .inCall(since: at(0)))
    #expect(machine.deadline == nil)
    #expect(machine.settle(at: at(70)).isEmpty)
  }

  @Test func gapLongerThanGraceEndsTheCallWhereTheSignalWentOff() {
    var machine = MeetingStateMachine(timing: timing)
    _ = machine.update(isActive: true, at: at(0))
    _ = machine.settle(at: at(3))
    _ = machine.update(isActive: false, at: at(60))
    #expect(machine.settle(at: at(67.9)).isEmpty)
    #expect(machine.settle(at: at(68)) == [.callEnded(start: at(0), end: at(60))])
    #expect(machine.phase == .idle)
    #expect(!machine.isInCall)
  }

  @Test func lateTimerIsRepairedByTheNextSignal() {
    var machine = MeetingStateMachine(timing: timing)
    _ = machine.update(isActive: true, at: at(0))
    // The timer never ran, and the signal goes off after the deadline: the call still counts.
    let transitions = machine.update(isActive: false, at: at(10))
    #expect(transitions == [.callStarted(since: at(0))])
    #expect(machine.isInCall)
    #expect(machine.settle(at: at(18)) == [.callEnded(start: at(0), end: at(10))])
  }

  @Test func signalAfterTheGraceStartsANewCall() {
    var machine = MeetingStateMachine(timing: timing)
    _ = machine.update(isActive: true, at: at(0))
    _ = machine.settle(at: at(3))
    _ = machine.update(isActive: false, at: at(20))
    let transitions = machine.update(isActive: true, at: at(100))
    #expect(transitions == [.callEnded(start: at(0), end: at(20))])
    #expect(machine.phase == .starting(since: at(100)))
  }

  @Test func repeatedSameSignalChangesNothing() {
    var machine = MeetingStateMachine(timing: timing)
    #expect(machine.update(isActive: false, at: at(0)).isEmpty)
    _ = machine.update(isActive: true, at: at(1))
    #expect(machine.update(isActive: true, at: at(2)).isEmpty)
    #expect(machine.phase == .starting(since: at(1)))
  }

  @Test func finishClosesACallInProgressAtTheGivenTime() {
    var machine = MeetingStateMachine(timing: timing)
    _ = machine.update(isActive: true, at: at(0))
    _ = machine.settle(at: at(3))
    #expect(machine.finish(at: at(500)) == [.callEnded(start: at(0), end: at(500))])
    #expect(machine.phase == .idle)
  }

  @Test func finishDuringTheGapEndsAtTheLastActiveTime() {
    var machine = MeetingStateMachine(timing: timing)
    _ = machine.update(isActive: true, at: at(0))
    _ = machine.settle(at: at(3))
    _ = machine.update(isActive: false, at: at(50))
    #expect(machine.finish(at: at(52)) == [.callEnded(start: at(0), end: at(50))])
  }

  @Test func finishBeforeConfirmationLeavesNoCall() {
    var machine = MeetingStateMachine(timing: timing)
    _ = machine.update(isActive: true, at: at(0))
    #expect(machine.finish(at: at(1)).isEmpty)
    #expect(machine.phase == .idle)
  }

  @Test func zeroStartDelayConfirmsImmediately() {
    var machine = MeetingStateMachine(timing: .init(startDelay: 0, endGrace: 0))
    #expect(machine.update(isActive: true, at: at(0)) == [.callStarted(since: at(0))])
    #expect(machine.update(isActive: false, at: at(5)) == [.callEnded(start: at(0), end: at(5))])
  }
}
