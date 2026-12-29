import Foundation
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import NotchCore
@testable import PluginVoiceCapture

/// The dictation mode of `VoiceCaptureModel` wired to the insertion, with fakes only.
@MainActor
struct VoiceInsertDictationTests {
  private struct Harness {
    let model: VoiceCaptureModel
    let host: VoiceCaptureFakeHost
    let transcriber: VoiceCaptureFakeTranscriber
    let parser: VoiceCaptureFakeParser
    let recorder: VoiceCaptureDispatchRecorder
    let platform: VoiceInsertFakePlatform
    let clock: VoiceCaptureClock
  }

  private func waitUntil(_ predicate: @MainActor () -> Bool) async {
    for _ in 0..<300 {
      if predicate() { return }
      await Task.yield()
    }
  }

  private func makeHarness(
    insertPreferences: VoiceInsertPreferences = VoiceInsertPreferences(),
    transcript: String = "write this down"
  ) throws -> Harness {
    let host = VoiceCaptureFakeHost()
    let context = PluginContext(
      manifest: VoiceCapturePlugin.manifest, host: host, store: VoiceCaptureMemoryStore())
    try context.setPreference(insertPreferences, forKey: VoiceInsertionModel.preferencesKey)
    let transcriber = VoiceCaptureFakeTranscriber()
    transcriber.state.withLock { $0.result = .success(transcript) }
    let parser = VoiceCaptureFakeParser()
    let recorder = VoiceCaptureDispatchRecorder()
    let platform = VoiceInsertFakePlatform()
    let clock = VoiceCaptureClock()
    let model = VoiceCaptureModel(
      context: context,
      transcriber: transcriber,
      intentParser: parser,
      permissions: VoiceCaptureFakePermissions(),
      eventKit: VoiceCaptureFakeEventKit(),
      dispatcher: recorder.dispatcher,
      hotkey: VoiceCaptureFakeHotkey(),
      time: clock.timeSource,
      insertServices: platform.services
    )
    return Harness(
      model: model, host: host, transcriber: transcriber, parser: parser, recorder: recorder,
      platform: platform, clock: clock)
  }

  @Test func startingTheModelNeverTouchesTheInsertionPlatform() throws {
    let h = try makeHarness()
    #expect(!h.platform.anyTouch)
    #expect(h.host.commands.contains { $0.key == "voice.dictate" })
    #expect(!h.host.commands.contains { $0.key == "voice.insert" })
  }

  @Test func dictationKeepsTheTranscriptInsteadOfParsingIt() async throws {
    let h = try makeHarness(transcript: "buy milk tomorrow")
    h.model.beginDictation()
    await waitUntil { h.model.insertion.hasPending }

    #expect(h.model.insertion.pending?.text == "buy milk tomorrow")
    #expect(h.model.insertion.pending?.target == VoiceInsertFakePlatform.notes)
    #expect(h.model.phase == .idle)
    #expect(h.parser.state.withLock { $0.calls } == 0)
    #expect(h.recorder.tasks.isEmpty && h.recorder.notes.isEmpty)
    #expect(h.platform.setCalls.isEmpty)
    #expect(h.platform.promptCalls == 0)

    // The notch offers Insert as an activity action and as a command.
    let activity = h.host.activities[VoiceCaptureModel.activityKey]
    #expect(activity?.action?.commandKey == "voice.insert")
    #expect(h.host.commands.contains { $0.key == "voice.insert" })
  }

  @Test func activityAndCommandsNeverCarryTheTranscript() async throws {
    let h = try makeHarness(transcript: "my secret sentence")
    h.model.beginDictation()
    await waitUntil { h.model.insertion.hasPending }
    let activity = try #require(h.host.activities[VoiceCaptureModel.activityKey])
    let rendered = "\(activity)"
    #expect(!rendered.contains("my secret sentence"))
    for command in h.host.commands { #expect(!command.title.contains("secret")) }
  }

  @Test func insertCommandInsertsIntoTheDictationTimeApp() async throws {
    let h = try makeHarness(transcript: "hello there")
    h.model.beginDictation()
    await waitUntil { h.model.insertion.hasPending }

    #expect(h.host.performCommand("voice.insert"))
    await waitUntil { h.model.insertion.state == .inserted(.accessibility) }
    #expect(h.platform.setCalls.first?.text == "hello there")
    #expect(h.platform.setCalls.first?.processID == 501)
    // The activity is gone once nothing is left to insert.
    #expect(h.host.activities[VoiceCaptureModel.activityKey] == nil)
  }

  @Test func dictationRemembersTheAppFrontmostAtStartNotAtTheEnd() async throws {
    let h = try makeHarness()
    h.model.beginDictation()
    h.platform.frontmost = VoiceInsertFakePlatform.mail
    await waitUntil { h.model.insertion.hasPending }
    h.model.insertion.insert()
    await waitUntil { h.model.insertion.state != .idle && !h.model.insertion.state.isBusy }
    #expect(h.model.insertion.state == .needsConfirmation(current: VoiceInsertFakePlatform.mail))
    #expect(h.platform.setCalls.isEmpty)
    let activity = h.host.activities[VoiceCaptureModel.activityKey]
    #expect(activity?.title == "Target changed")
    #expect(activity?.action?.commandKey == "voice.insert.confirm")
  }

  @Test func autoInsertAfterDictationInsertsWhenEnabled() async throws {
    let h = try makeHarness(
      insertPreferences: VoiceInsertPreferences(insertAutomaticallyAfterDictation: true),
      transcript: "auto words")
    h.model.beginDictation()
    await waitUntil { h.model.insertion.state == .inserted(.accessibility) }
    #expect(h.platform.setCalls.first?.text == "auto words")
  }

  @Test func commandCaptureDropsAPendingDictation() async throws {
    let h = try makeHarness()
    h.model.beginDictation()
    await waitUntil { h.model.insertion.hasPending }
    h.model.beginCapture()
    #expect(!h.model.insertion.hasPending)
  }

  @Test func cancelDropsAPendingDictation() async throws {
    let h = try makeHarness()
    h.model.beginDictation()
    await waitUntil { h.model.insertion.hasPending }
    h.model.cancel()
    #expect(!h.model.insertion.hasPending)
    #expect(h.host.activities[VoiceCaptureModel.activityKey] == nil)
    #expect(!h.host.commands.contains { $0.key == "voice.insert" })
  }

  @Test func stopRestoresThePasteboardAndLeavesNoTaskBehind() async throws {
    let h = try makeHarness(
      insertPreferences: VoiceInsertPreferences(allowClipboardPasteFallback: true))
    h.platform.probe = VoiceInsertFakePlatform.notWritableProbe
    h.model.beginDictation()
    await waitUntil { h.model.insertion.hasPending }
    h.model.insertion.insert()
    await waitUntil { h.model.insertion.state == .inserted(.pasteboard) }
    #expect(h.platform.restores.isEmpty)

    h.model.stop()
    #expect(h.platform.restores == [VoiceInsertFakePlatform.originalClipboard])
    #expect(h.host.commands.isEmpty)
    #expect(h.host.activities[VoiceCaptureModel.activityKey] == nil)
    h.clock.advance(by: 600)
    await Task.yield()
    #expect(h.clock.pendingWaiterCount == 0)
    #expect(h.platform.restores.count == 1)
  }

  @Test func failedClipboardRestoreIsSurfacedAsAnActivityAfterTheResultRow() async throws {
    let h = try makeHarness(
      insertPreferences: VoiceInsertPreferences(allowClipboardPasteFallback: true))
    h.platform.probe = VoiceInsertFakePlatform.notWritableProbe
    h.platform.failRestore = true
    h.model.beginDictation()
    await waitUntil { h.model.insertion.hasPending }
    h.model.insertion.insert()
    await waitUntil { h.model.insertion.state == .inserted(.pasteboard) }
    await waitUntil { h.clock.pendingWaiterCount >= 1 }
    h.clock.advance(by: VoicePasteboardPolicy.restoreDelay)
    await waitUntil { h.model.insertion.clipboardNotice != nil }

    let activity = try #require(h.host.activities[VoiceCaptureModel.activityKey])
    #expect(activity.title == "Clipboard")
  }

  @Test func dictationSkipsInsertionForAnEmptyTranscript() async throws {
    let h = try makeHarness(transcript: "   ")
    h.model.beginDictation()
    await waitUntil { if case .failed = h.model.phase { true } else { false } }
    #expect(!h.model.insertion.hasPending)
  }
}
