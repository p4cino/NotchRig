import Foundation
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginVoiceCapture

@MainActor
struct VoiceCaptureConfirmationTests {
  private func makeHarness(
    transcript: String,
    clock: VoiceCaptureClock = VoiceCaptureClock(),
    preferences: VoiceCapturePreferences = VoiceCapturePreferences()
  ) throws -> (
    VoiceCaptureModel,
    VoiceCaptureFakeHost,
    VoiceCaptureFakeTranscriber,
    VoiceCaptureFakePermissions,
    VoiceCaptureFakeEventKit,
    VoiceCaptureDispatchRecorder,
    VoiceCaptureFakeHotkey
  ) {
    let store = VoiceCaptureMemoryStore()
    let host = VoiceCaptureFakeHost()
    let context = PluginContext(manifest: VoiceCapturePlugin.manifest, host: host, store: store)
    try context.setPreference(preferences, forKey: VoiceCaptureModel.preferencesKey)

    let transcriber = VoiceCaptureFakeTranscriber()
    transcriber.state.withLock { $0.result = .success(transcript) }
    let permissions = VoiceCaptureFakePermissions()
    let eventKit = VoiceCaptureFakeEventKit()
    let recorder = VoiceCaptureDispatchRecorder()
    let hotkey = VoiceCaptureFakeHotkey()

    let model = VoiceCaptureModel(
      context: context,
      transcriber: transcriber,
      intentParser: VoiceCaptureFakeParser(),
      permissions: permissions,
      eventKit: eventKit,
      dispatcher: recorder.dispatcher,
      hotkey: hotkey,
      time: clock.timeSource
    )
    return (model, host, transcriber, permissions, eventKit, recorder, hotkey)
  }

  private func waitUntil(_ predicate: @MainActor () -> Bool) async {
    for _ in 0..<100 {
      if predicate() { return }
      await Task.yield()
    }
  }

  @Test func requiresConfirmationAlwaysTrueForCalendarBookmarkKeepAwake() {
    #expect(VoiceIntent(kind: .calendarEvent, title: "Meeting").requiresConfirmation)
    #expect(VoiceIntent(kind: .bookmark, title: "Tab").requiresConfirmation)
    #expect(VoiceIntent(kind: .keepAwake, title: "Awake").requiresConfirmation)
    #expect(!VoiceIntent(kind: .reminder, title: "Milk").requiresConfirmation)
    #expect(!VoiceIntent(kind: .task, title: "PR").requiresConfirmation)
    #expect(!VoiceIntent(kind: .quickNote, title: "Idea").requiresConfirmation)
    #expect(!VoiceIntent(kind: .timer, title: "Focus").requiresConfirmation)
  }

  @Test func calendarEventWaitsForConfirmAndRequestsCalendarsLazily() async throws {
    let (model, host, _, permissions, eventKit, _, _) = try makeHarness(
      transcript: "Schedule meeting Sync tomorrow at 10:00")
    model.beginCapture()
    await waitUntil {
      if case .awaitingConfirmation = model.phase { return true }
      return false
    }

    // Must NOT execute or request calendar permission before confirm().
    #expect(eventKit.state.withLock { $0.events.count } == 0)
    #expect(permissions.state.withLock { $0.calendarsCalls } == 0)
    #expect(host.activities[VoiceCaptureModel.activityKey]?.action?.commandKey == "voice.confirm")

    model.confirm()
    // Double confirm must execute only once.
    model.confirm()
    await waitUntil {
      if case .completed = model.phase { return true }
      return false
    }

    #expect(permissions.state.withLock { $0.calendarsCalls } == 1)
    #expect(eventKit.state.withLock { $0.events.count } == 1)
  }

  @Test func bookmarkAndKeepAwakeGateBeforeExecution() async throws {
    let (bookmarkModel, _, _, _, _, bookmarkRecorder, _) = try makeHarness(
      transcript: "Save current tab")
    bookmarkModel.beginCapture()
    await waitUntil {
      if case .awaitingConfirmation = bookmarkModel.phase { return true }
      return false
    }
    #expect(bookmarkRecorder.bookmarkCalls == 0)
    bookmarkModel.confirm()
    await waitUntil {
      if case .completed = bookmarkModel.phase { return true }
      return false
    }
    #expect(bookmarkRecorder.bookmarkCalls == 1)

    let (awakeModel, _, _, _, _, awakeRecorder, _) = try makeHarness(
      transcript: "Keep awake for 15 minutes")
    awakeModel.beginCapture()
    await waitUntil {
      if case .awaitingConfirmation = awakeModel.phase { return true }
      return false
    }
    #expect(awakeRecorder.keepAwakeActions.isEmpty)
    awakeModel.confirm()
    await waitUntil {
      if case .completed = awakeModel.phase { return true }
      return false
    }
    #expect(awakeRecorder.keepAwakeActions == [.fifteenMinutes])
  }

  @Test func cancelAndTimeoutNeverExecuteAndDoNotPromptCalendars() async throws {
    let clock = VoiceCaptureClock()
    let (cancelModel, host, _, permissions, eventKit, _, _) = try makeHarness(
      transcript: "Calendar event Demo tomorrow at 11:00", clock: clock)
    cancelModel.beginCapture()
    await waitUntil {
      if case .awaitingConfirmation = cancelModel.phase { return true }
      return false
    }
    cancelModel.cancel()
    #expect(cancelModel.phase == .idle)
    #expect(host.activities.isEmpty)
    #expect(permissions.state.withLock { $0.calendarsCalls } == 0)
    #expect(eventKit.state.withLock { $0.events.isEmpty })

    let timeoutClock = VoiceCaptureClock()
    var prefs = VoiceCapturePreferences()
    prefs.confirmationTimeoutSeconds = 15
    let (timeoutModel, timeoutHost, _, timeoutPerms, timeoutEK, _, _) = try makeHarness(
      transcript: "Calendar event TimeoutTest tomorrow at 12:00",
      clock: timeoutClock,
      preferences: prefs
    )
    timeoutModel.beginCapture()
    await waitUntil {
      if case .awaitingConfirmation = timeoutModel.phase { return true }
      return false
    }
    await waitUntil { timeoutClock.pendingWaiterCount == 1 }

    timeoutClock.advance(by: 15)
    await waitUntil { timeoutModel.phase == .idle }

    #expect(timeoutHost.activities.isEmpty)
    #expect(timeoutPerms.state.withLock { $0.calendarsCalls } == 0)
    #expect(timeoutEK.state.withLock { $0.events.isEmpty })
  }

  @Test func reminderTaskNoteTimerExecuteWithoutConfirmation() async throws {
    let (remModel, _, _, remPerms, remEK, _, _) = try makeHarness(
      transcript: "Remind me in 10 minutes call Bob")
    remModel.beginCapture()
    await waitUntil {
      if case .completed = remModel.phase { return true }
      return false
    }
    #expect(remPerms.state.withLock { $0.remindersCalls } == 1)
    #expect(remEK.state.withLock { $0.reminders.count } == 1)

    let (taskModel, _, _, _, _, taskRec, _) = try makeHarness(transcript: "Add task review PR")
    taskModel.beginCapture()
    await waitUntil {
      if case .completed = taskModel.phase { return true }
      return false
    }
    #expect(taskRec.tasks.count == 1)
    #expect(taskRec.tasks.first?.title == "review PR")

    let (noteModel, _, _, _, _, noteRec, _) = try makeHarness(transcript: "Quick note ship v2")
    noteModel.beginCapture()
    await waitUntil {
      if case .completed = noteModel.phase { return true }
      return false
    }
    #expect(noteRec.notes == ["ship v2"])

    let (timerModel, _, _, _, _, timerRec, _) = try makeHarness(transcript: "Start pomodoro")
    timerModel.beginCapture()
    await waitUntil {
      if case .completed = timerModel.phase { return true }
      return false
    }
    #expect(timerRec.timers == [.pomodoro])
  }
}
