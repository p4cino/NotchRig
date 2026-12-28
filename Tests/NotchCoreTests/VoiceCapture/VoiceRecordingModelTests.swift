import Foundation
import Testing

@testable import NotchPluginSDK
@testable import PluginVoiceCapture

@MainActor
struct VoiceRecordingModelTests {
  private struct Rig {
    let model: VoiceCaptureModel
    let host: VoiceCaptureFakeHost
    let transcriber: VoiceCaptureFakeTranscriber
    let permissions: VoiceCaptureFakePermissions
    let eventKit: VoiceCaptureFakeEventKit
    let parser: VoiceCaptureFakeParser
    let recorder: VoiceCaptureDispatchRecorder
    let summarizer: VoiceSummaryFakeSummarizer
    let handoff: VoiceAgentFakeHandoff
  }

  private func makeRig(preferences: VoiceCapturePreferences = VoiceCapturePreferences()) throws
    -> Rig
  {
    let store = VoiceCaptureMemoryStore()
    let host = VoiceCaptureFakeHost()
    let context = PluginContext(manifest: VoiceCapturePlugin.manifest, host: host, store: store)
    try context.setPreference(preferences, forKey: VoiceCaptureModel.preferencesKey)
    let transcriber = VoiceCaptureFakeTranscriber()
    let permissions = VoiceCaptureFakePermissions()
    let eventKit = VoiceCaptureFakeEventKit()
    let parser = VoiceCaptureFakeParser()
    let recorder = VoiceCaptureDispatchRecorder()
    let summarizer = VoiceSummaryFakeSummarizer()
    let handoff = VoiceAgentFakeHandoff()
    let model = VoiceCaptureModel(
      context: context,
      transcriber: transcriber,
      intentParser: parser,
      permissions: permissions,
      eventKit: eventKit,
      dispatcher: recorder.dispatcher,
      hotkey: VoiceCaptureFakeHotkey(),
      time: VoiceCaptureClock().timeSource,
      summarizer: summarizer,
      agentHandoff: handoff,
      folderChooser: VoiceAgentFakeFolderChooser()
    )
    return Rig(
      model: model, host: host, transcriber: transcriber, permissions: permissions,
      eventKit: eventKit, parser: parser, recorder: recorder, summarizer: summarizer,
      handoff: handoff)
  }

  @Test func startAndRecordingCommandAreInertUntilPressed() throws {
    let rig = try makeRig()
    #expect(rig.host.commands.contains { $0.key == "voice.record" })
    #expect(!rig.model.workspace.isOpen)
    #expect(rig.transcriber.state.withLock { $0.transcribeCalls } == 0)
    #expect(rig.permissions.state.withLock { $0.micCalls } == 0)
    #expect(rig.summarizer.state.withLock { $0.availabilityChecks + $0.calls } == 0)
  }

  @Test func recordingKeepsTheTranscriptAndRunsNoAction() async throws {
    let rig = try makeRig()
    rig.transcriber.state.withLock { $0.result = .success("add task buy milk. We met on Monday.") }
    rig.model.beginRecording()
    await voiceSummaryWait { rig.model.workspace.isOpen }
    #expect(rig.model.workspace.isOpen)
    #expect(rig.model.workspace.transcript == "add task buy milk. We met on Monday.")
    #expect(rig.model.phase == .idle)
    // The words "add task" are text here, not a command.
    #expect(rig.parser.state.withLock { $0.calls } == 0)
    #expect(rig.recorder.tasks.isEmpty && rig.recorder.notes.isEmpty)
    #expect(rig.eventKit.state.withLock { $0.reminders.isEmpty && $0.events.isEmpty })
    // And nothing is summarized or sent until a button is pressed.
    #expect(rig.summarizer.state.withLock { $0.availabilityChecks + $0.calls } == 0)
    #expect(rig.handoff.requests.isEmpty)
    #expect(rig.host.activities[VoiceCaptureModel.activityKey] == nil)
  }

  @Test func recordingStillRequestsPermissionsOnlyAfterThePress() async throws {
    let rig = try makeRig()
    rig.model.beginRecording()
    await voiceSummaryWait { rig.model.workspace.isOpen }
    #expect(rig.permissions.state.withLock { $0.micCalls } == 1)
    #expect(rig.permissions.state.withLock { $0.speechCalls } == 1)
    #expect(rig.permissions.state.withLock { $0.remindersCalls + $0.calendarsCalls } == 0)
  }

  @Test func summarizeRecordingHonoursTheFoundationModelsSetting() async throws {
    var off = VoiceCapturePreferences()
    off.useFoundationModels = false
    let rig = try makeRig(preferences: off)
    rig.model.beginRecording()
    await voiceSummaryWait { rig.model.workspace.isOpen }
    rig.model.summarizeRecording()
    #expect(rig.model.workspace.summaryState == .unavailable(.disabledInSettings))
    #expect(rig.summarizer.state.withLock { $0.calls } == 0)

    let on = try makeRig()
    on.model.beginRecording()
    await voiceSummaryWait { on.model.workspace.isOpen }
    on.model.summarizeRecording()
    await voiceSummaryWait { on.model.workspace.summaryState == .ready }
    #expect(on.model.workspace.summary?.source == .foundationModels)
    #expect(on.summarizer.state.withLock { $0.lastLanguage } == .auto)
  }

  @Test func emptyRecordingFailsAndOpensNothing() async throws {
    let rig = try makeRig()
    rig.transcriber.state.withLock { $0.result = .success("  \n ") }
    rig.model.beginRecording()
    await voiceSummaryWait { rig.model.phase == .failed(.emptyTranscript) }
    #expect(rig.model.phase == .failed(.emptyTranscript))
    #expect(!rig.model.workspace.isOpen)
  }

  @Test func retryRepeatsTheKindOfCaptureThatFailed() async throws {
    let rig = try makeRig()
    rig.transcriber.state.withLock { $0.result = .failure(VoiceCaptureError.emptyTranscript) }
    rig.model.beginRecording()
    await voiceSummaryWait { rig.model.phase == .failed(.emptyTranscript) }
    rig.transcriber.state.withLock { $0.result = .success("Second try works.") }
    rig.model.retryCapture()
    await voiceSummaryWait { rig.model.workspace.isOpen }
    #expect(rig.model.workspace.transcript == "Second try works.")
    #expect(rig.parser.state.withLock { $0.calls } == 0)
  }

  @Test func commandCaptureLeavesAnOpenRecordingAlone() async throws {
    let rig = try makeRig()
    rig.transcriber.state.withLock { $0.result = .success("My recording") }
    rig.model.beginRecording()
    await voiceSummaryWait { rig.model.workspace.isOpen }
    rig.transcriber.state.withLock { $0.result = .success("add task buy milk") }
    rig.model.beginCapture()
    await voiceSummaryWait { rig.recorder.tasks.count == 1 }
    #expect(rig.recorder.tasks.map(\.title) == ["buy milk"])
    #expect(rig.model.workspace.transcript == "My recording")
  }

  @Test func newRecordingReplacesTheOldOneOnlyWhenItSucceeds() async throws {
    let rig = try makeRig()
    rig.transcriber.state.withLock { $0.result = .success("First") }
    rig.model.beginRecording()
    await voiceSummaryWait { rig.model.workspace.isOpen }

    rig.transcriber.state.withLock {
      $0.result = .success("Second")
      $0.holdUntilFinished = true
    }
    rig.model.beginRecording()
    await voiceSummaryWait { rig.model.phase != .idle }
    #expect(rig.model.workspace.transcript == "First")
    rig.model.cancel()
    #expect(rig.model.workspace.transcript == "First")

    rig.transcriber.state.withLock { $0.holdUntilFinished = false }
    rig.model.beginRecording()
    await voiceSummaryWait { rig.model.workspace.transcript == "Second" }
    #expect(rig.model.workspace.transcript == "Second")
  }

  @Test func stopDropsTheRecordingAndNothingArrivesAfterwards() async throws {
    let rig = try makeRig()
    rig.model.beginRecording()
    await voiceSummaryWait { rig.model.workspace.isOpen }
    rig.summarizer.state.withLock { $0.hold = true }
    rig.model.summarizeRecording()
    await voiceSummaryWait { rig.summarizer.state.withLock { $0.pending != nil } }
    rig.model.stop()
    rig.summarizer.release()
    await voiceSummaryWait { false }
    #expect(!rig.model.workspace.isOpen)
    #expect(rig.model.workspace.transcript.isEmpty)
    #expect(rig.model.workspace.summary == nil)
    rig.model.beginRecording()
    #expect(rig.transcriber.state.withLock { $0.transcribeCalls } == 1)
  }

  @Test func recordCommandStartsARecording() async throws {
    let rig = try makeRig()
    #expect(rig.host.performCommand("voice.record"))
    await voiceSummaryWait { rig.model.workspace.isOpen }
    #expect(rig.model.workspace.isOpen)
  }

  @Test func theNotchStripShowsNoWordsOfADictatedNote() async throws {
    let rig = try makeRig()
    rig.transcriber.state.withLock {
      $0.partials = ["my private dictation"]
      $0.holdUntilFinished = true
    }
    rig.model.beginRecording()
    await voiceSummaryWait { rig.transcriber.state.withLock { $0.pendingContinuation != nil } }
    #expect(rig.host.activities[VoiceCaptureModel.activityKey]?.content == .text("Recording…"))
    rig.model.cancel()
  }

  @Test func recordingAgainIsRefusedWhileTheNoteIsWithAnAgent() async throws {
    let rig = try makeRig()
    rig.model.beginRecording()
    await voiceSummaryWait { rig.model.workspace.isOpen }
    rig.handoff.holds = true
    let workspace = rig.model.workspace
    workspace.selectedRunnerID = "claude"
    workspace.agentDirectoryText = FileManager.default.temporaryDirectory.path(
      percentEncoded: false)
    workspace.sendToAgent()
    await voiceSummaryWait { !rig.handoff.requests.isEmpty }
    #expect(workspace.isAgentRunning)

    // Neither the button nor the Command Palette may replace the note under a running agent.
    rig.model.beginRecording()
    #expect(rig.host.performCommand("voice.record"))
    #expect(rig.transcriber.state.withLock { $0.transcribeCalls } == 1)
    #expect(rig.model.phase == .idle)
    #expect(workspace.isAgentRunning)

    workspace.cancelAgent()
    await voiceSummaryWait { !workspace.isAgentRunning }
    rig.model.beginRecording()
    await voiceSummaryWait { rig.transcriber.state.withLock { $0.transcribeCalls } == 2 }
    #expect(rig.transcriber.state.withLock { $0.transcribeCalls } == 2)
  }

  @Test func aRecordingIsNotADictationAndADictationIsNotARecording() async throws {
    let rig = try makeRig()
    rig.transcriber.state.withLock { $0.result = .success("A recorded note.") }
    rig.model.beginRecording()
    await voiceSummaryWait { rig.model.workspace.isOpen }
    #expect(!rig.model.insertion.hasPending)

    rig.model.workspace.discard()
    rig.transcriber.state.withLock { $0.result = .success("A dictation.") }
    rig.model.beginDictation()
    await voiceSummaryWait { rig.model.insertion.hasPending }
    #expect(rig.model.insertion.hasPending)
    #expect(!rig.model.workspace.isOpen)
    #expect(rig.host.performCommand("voice.dictate"))
  }
}
