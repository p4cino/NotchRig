import Testing

@testable import PluginAudioWaveform

struct AudioWaveformProcessTapSessionTests {
  private let recorder = TapRecorder()

  private func makeSession() -> ProcessTapSession {
    ProcessTapSession(backend: recorder.makeBackend(), ring: SampleRing())
  }

  @Test func startRunsTheStepsInOrderAndStopTearsDownInReverse() throws {
    let session = makeSession()
    try session.start()
    #expect(session.isRunning)
    #expect(recorder.events == [.makeBackend, .createTap, .readFormat, .createAggregate, .startIO])

    recorder.clear()
    session.stop()
    #expect(recorder.events == [.stopIO, .destroyAggregate, .destroyTap])
    #expect(!session.isRunning)
  }

  @Test func stopTwiceAddsNothing() throws {
    let session = makeSession()
    try session.start()
    session.stop()
    let events = recorder.events
    session.stop()
    #expect(recorder.events == events)
  }

  @Test func stopWithoutStartTouchesNothing() {
    let session = makeSession()
    session.stop()
    #expect(recorder.events == [.makeBackend])
  }

  @Test func deinitStopsARunningSession() throws {
    var session: ProcessTapSession? = makeSession()
    try session?.start()
    recorder.clear()
    session = nil
    #expect(recorder.events == [.stopIO, .destroyAggregate, .destroyTap])
  }

  @Test(
    arguments: [
      (TapEvent.createTap, [TapEvent]()),
      (.readFormat, [.destroyTap]),
      (.createAggregate, [.destroyTap]),
      (.startIO, [.stopIO, .destroyAggregate, .destroyTap]),
    ])
  func failedStartRollsBackTheStepsAlreadyDone(failing: TapEvent, rollback: [TapEvent]) {
    recorder.failing = failing
    let session = makeSession()
    #expect(throws: ProcessTapError.self) { try session.start() }
    #expect(recorder.teardown == rollback)
    #expect(!session.isRunning)

    // The session is finished: neither stopping nor dropping it repeats the rollback.
    session.stop()
    #expect(recorder.teardown == rollback)
  }

  @Test func failedStartReportsTheFailingStep() {
    recorder.failing = .createAggregate
    let session = makeSession()
    #expect(throws: ProcessTapError.createAggregateFailed(-2)) { try session.start() }
  }

  @Test func nonFloatFormatIsRefusedAndRolledBack() {
    recorder.isFloat = false
    let session = makeSession()
    #expect(throws: ProcessTapError.unsupportedFormat) { try session.start() }
    #expect(recorder.events == [.makeBackend, .createTap, .readFormat, .destroyTap])
  }

  @Test func aFinishedSessionCannotBeStartedAgain() throws {
    let session = makeSession()
    try session.start()
    session.stop()
    recorder.clear()
    try session.start()
    #expect(recorder.events.isEmpty)
    #expect(!session.isRunning)
  }

  @Test func startingTwiceDoesNotRepeatTheSteps() throws {
    let session = makeSession()
    try session.start()
    let events = recorder.events
    try session.start()
    #expect(recorder.events == events)
  }

  @Test func probeTearsDownInTheSameOrder() {
    #expect(ProcessTapProbe.run(backend: recorder.makeBackend()))
    #expect(
      recorder.events == [
        .makeBackend, .createTap, .readFormat, .createAggregate, .startIO,
        .stopIO, .destroyAggregate, .destroyTap,
      ])
  }

  @Test func probeReportsFailureAndRollsBack() {
    recorder.failing = .createAggregate
    #expect(!ProcessTapProbe.run(backend: recorder.makeBackend()))
    #expect(recorder.teardown == [.destroyTap])
  }
}

struct AudioWaveformCaptureGateTests {
  @Test func capturesOnlyWhenConnectedAndAnySurfaceVisibleAndPlaying() {
    for isConnected in [false, true] {
      for isExpandedVisible in [false, true] {
        for isCompactVisible in [false, true] {
          for isStopped in [false, true] {
            for playbackAllows in [false, true] {
              let gate = CaptureGate(
                isConnected: isConnected,
                isExpandedVisible: isExpandedVisible,
                isCompactVisible: isCompactVisible,
                isStopped: isStopped,
                playbackAllows: playbackAllows
              )
              let expected =
                isConnected && (isExpandedVisible || isCompactVisible) && !isStopped
                && playbackAllows
              #expect(gate.shouldCapture == expected)
            }
          }
        }
      }
    }
  }

  @Test func playbackAllowsWhenUnknownOrAnyPlayerPlays() {
    #expect(CaptureGate.playbackAllows([]), "no player attached: unknown, so the view decides")
    #expect(CaptureGate.playbackAllows([true]))
    #expect(CaptureGate.playbackAllows([false, true]))
    #expect(!CaptureGate.playbackAllows([false]))
    #expect(!CaptureGate.playbackAllows([false, false]))
  }
}
