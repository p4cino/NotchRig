import Foundation
import Testing

@testable import PluginMeetingStatus

struct MeetingMinutesLedgerTests {
  private let calendar = MeetingStatusTime.utc
  private func date(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 12) -> Date {
    MeetingStatusTime.date(day, hour, minute, month: month)
  }

  @Test func recordsMinutesOnTheDayOfTheCall() {
    var ledger = MeetingMinutesLedger()
    ledger.record(from: date(28, 9), to: date(28, 9, 45), calendar: calendar)
    ledger.record(from: date(28, 14), to: date(28, 14, 30), calendar: calendar)
    let days = ledger.days(endingAt: date(28, 18), calendar: calendar)
    #expect(days.count == 7)
    #expect(days.last?.minutes == 75)
    #expect(days.dropLast().allSatisfy { $0.seconds == 0 })
    #expect(ledger.totalMinutes(endingAt: date(28, 18), calendar: calendar) == 75)
  }

  @Test func daysAreOldestFirstAndIncludeEmptyOnes() {
    let ledger = MeetingMinutesLedger()
    let days = ledger.days(endingAt: date(28, 12), calendar: calendar)
    #expect(days.first?.day == calendar.startOfDay(for: date(22, 0)))
    #expect(days.last?.day == calendar.startOfDay(for: date(28, 0)))
    #expect(days.map(\.minutes) == [0, 0, 0, 0, 0, 0, 0])
  }

  @Test func aCallAcrossMidnightIsSplitBetweenTheDays() {
    var ledger = MeetingMinutesLedger()
    ledger.record(from: date(27, 23, 30), to: date(28, 0, 45), calendar: calendar)
    let days = ledger.days(endingAt: date(28, 9), calendar: calendar)
    #expect(days[5].minutes == 30)
    #expect(days[6].minutes == 45)
  }

  @Test func daysOutsideTheWindowAreDropped() {
    var ledger = MeetingMinutesLedger()
    ledger.record(from: date(20, 9), to: date(20, 10), calendar: calendar)
    ledger.record(from: date(22, 9), to: date(22, 10), calendar: calendar)
    ledger.prune(now: date(28, 9), calendar: calendar)
    #expect(ledger.secondsByDay.keys.sorted() == ["2026-12-22"])
    #expect(ledger.totalMinutes(endingAt: date(28, 9), calendar: calendar) == 60)
  }

  @Test func theWindowMovesWithTheDateEvenWithoutPruning() {
    var ledger = MeetingMinutesLedger()
    ledger.record(from: date(22, 9), to: date(22, 10), calendar: calendar)
    #expect(ledger.totalMinutes(endingAt: date(28, 9), calendar: calendar) == 60)
    #expect(ledger.totalMinutes(endingAt: date(29, 9), calendar: calendar) == 0)
  }

  @Test func emptyOrBackwardsSpansRecordNothing() {
    var ledger = MeetingMinutesLedger()
    ledger.record(from: date(28, 9), to: date(28, 9), calendar: calendar)
    ledger.record(from: date(28, 10), to: date(28, 9), calendar: calendar)
    #expect(ledger.secondsByDay.isEmpty)
  }

  @Test func anAbsurdSpanIsCappedToTheWindow() {
    var ledger = MeetingMinutesLedger()
    ledger.record(from: date(1, 0, month: 6), to: date(28, 12), calendar: calendar)
    let total = ledger.secondsByDay.values.reduce(0, +)
    #expect(Double(total) <= MeetingMinutesLedger.longestSpan)
    #expect(ledger.secondsByDay.count <= 8)
  }

  @Test func restoredLedgerKeepsOnlyWellFormedDaysInsideTheWindow() {
    let stored = [
      "2026-12-28": 600,
      "2026-12-27": 999_999,  // more than a day: clamped
      "2026-12-01": 600,  // outside the window
      "not-a-day": 600,
      "2026-12-26": -5,
      "2026-12-25": 0,
    ]
    let ledger = MeetingMinutesLedger.restored(
      from: stored, now: date(28, 9), calendar: calendar)
    #expect(ledger.secondsByDay == ["2026-12-28": 600, "2026-12-27": 86_400])
  }

  @Test func dayKeyIsZeroPaddedInTheCalendarsTimeZone() {
    #expect(
      MeetingMinutesLedger.key(for: date(3, 12, month: 1), calendar: calendar) == "2026-01-03")
  }

  @Test func ledgerHoldsNothingButDayKeysAndSeconds() {
    var ledger = MeetingMinutesLedger()
    ledger.record(from: date(28, 9), to: date(28, 10), calendar: calendar)
    let encoded = String(
      decoding: (try? JSONEncoder().encode(ledger.secondsByDay)) ?? Data(), as: UTF8.self)
    #expect(encoded == "{\"2026-12-28\":3600}")
  }
}

struct MeetingStatusFormattingTests {
  @Test func durationsAreShortAndReadable() {
    #expect(MeetingStatusFormatting.duration(minutes: 0) == "0 min")
    #expect(MeetingStatusFormatting.duration(minutes: 45) == "45 min")
    #expect(MeetingStatusFormatting.duration(minutes: 60) == "1 h")
    #expect(MeetingStatusFormatting.duration(minutes: 65) == "1 h 05 min")
    #expect(MeetingStatusFormatting.duration(minutes: 200) == "3 h 20 min")
    #expect(MeetingStatusFormatting.duration(minutes: -4) == "0 min")
  }

  @Test func activityTitleNamesTheAppOnlyWhenKnown() {
    #expect(MeetingStatusFormatting.activityTitle(appName: nil) == "In a call")
    #expect(MeetingStatusFormatting.activityTitle(appName: "") == "In a call")
    #expect(MeetingStatusFormatting.activityTitle(appName: "Zoom") == "In a call · Zoom")
  }

  @Test func sourceSummaryDoesNotClaimMoreThanTheSystemSaid() {
    func summary(_ mic: Bool, _ camera: Bool) -> String {
      MeetingStatusFormatting.sourceSummary(
        MeetingSignalSnapshot(isMicrophoneInUse: mic, isCameraInUse: camera, appName: nil))
    }
    #expect(summary(true, true) == "Microphone and camera in use")
    #expect(summary(true, false) == "Microphone in use")
    #expect(summary(false, true) == "Camera in use")
    #expect(summary(false, false) == "Microphone and camera idle")
  }
}

struct MeetingSignalInterpretationTests {
  private let me: Int32 = 100

  private func client(_ pid: Int32, _ name: String?) -> MeetingInputClient {
    MeetingInputClient(processID: pid, bundleID: nil, displayName: name)
  }

  @Test func nothingRunningIsIdle() {
    #expect(MeetingSignalSnapshot.interpret(MeetingRawSignals(), ownProcessID: me) == .idle)
  }

  @Test func anotherAppCapturingIsAMicrophoneInUseAndIsNamed() {
    let raw = MeetingRawSignals(inputDeviceRunning: true, inputClients: [client(7, "Zoom")])
    let snapshot = MeetingSignalSnapshot.interpret(raw, ownProcessID: me)
    #expect(snapshot.isMicrophoneInUse)
    #expect(snapshot.appName == "Zoom")
  }

  @Test func ourOwnCaptureIsNotACall() {
    let raw = MeetingRawSignals(inputDeviceRunning: true, inputClients: [client(me, "Notch Hub")])
    #expect(MeetingSignalSnapshot.interpret(raw, ownProcessID: me) == .idle)
  }

  @Test func ourOwnCaptureAlongsideAnotherAppNamesOnlyTheOther() {
    let raw = MeetingRawSignals(
      inputDeviceRunning: true, inputClients: [client(me, "Notch Hub"), client(7, "Teams")])
    let snapshot = MeetingSignalSnapshot.interpret(raw, ownProcessID: me)
    #expect(snapshot.isMicrophoneInUse)
    #expect(snapshot.appName == "Teams")
  }

  @Test func aRunningDeviceWithoutAnyKnownClientIsStillAMicrophoneInUseButGeneric() {
    let raw = MeetingRawSignals(inputDeviceRunning: true)
    let snapshot = MeetingSignalSnapshot.interpret(raw, ownProcessID: me)
    #expect(snapshot.isMicrophoneInUse)
    #expect(snapshot.appName == nil)
  }

  @Test func aClientWithoutANameIsGeneric() {
    let raw = MeetingRawSignals(inputClients: [client(7, nil)])
    let snapshot = MeetingSignalSnapshot.interpret(raw, ownProcessID: me)
    #expect(snapshot.isMicrophoneInUse)
    #expect(snapshot.appName == nil)
  }

  @Test func processFlagCoversADeviceWhoseOwnFlagStaysOff() {
    // A headset whose device flag also follows playback is not trusted, the process flag is.
    let raw = MeetingRawSignals(inputDeviceRunning: false, inputClients: [client(7, "Slack")])
    #expect(MeetingSignalSnapshot.interpret(raw, ownProcessID: me).isMicrophoneInUse)
  }

  @Test func cameraAloneIsActiveWithoutAnApp() {
    let raw = MeetingRawSignals(cameraInUse: true)
    let snapshot = MeetingSignalSnapshot.interpret(raw, ownProcessID: me)
    #expect(snapshot.isActive)
    #expect(snapshot.isCameraInUse)
    #expect(!snapshot.isMicrophoneInUse)
    #expect(snapshot.appName == nil)
  }

  @Test func twoAppsGiveTheSameNameWhateverTheOrder() {
    let a = MeetingRawSignals(inputClients: [client(7, "Zoom"), client(8, "Discord")])
    let b = MeetingRawSignals(inputClients: [client(8, "Discord"), client(7, "Zoom")])
    #expect(MeetingSignalSnapshot.interpret(a, ownProcessID: me).appName == "Discord")
    #expect(MeetingSignalSnapshot.interpret(b, ownProcessID: me).appName == "Discord")
  }

  @Test func helperProcessNamesAreCleanedToTheApp() {
    #expect(MeetingAppName.cleaned("Google Chrome Helper (Renderer)") == "Google Chrome")
    #expect(MeetingAppName.cleaned("Google Chrome Helper") == "Google Chrome")
    #expect(MeetingAppName.cleaned("zoom.us") == "zoom.us")
    #expect(MeetingAppName.cleaned("  Slack  ") == "Slack")
  }
}
