import Foundation
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import NotchCore
@testable import PluginVoiceCapture

@MainActor
struct VoiceCaptureLifecycleTests {
  private func waitUntil(_ predicate: @MainActor () -> Bool) async {
    for _ in 0..<100 {
      if predicate() { return }
      await Task.yield()
    }
  }

  private func makeModel(
    preferences: VoiceCapturePreferences = VoiceCapturePreferences()
  ) throws -> (
    VoiceCaptureModel,
    PluginContext,
    VoiceCaptureFakeHost,
    VoiceCaptureFakeTranscriber,
    VoiceCaptureFakePermissions,
    VoiceCaptureFakeEventKit,
    VoiceCaptureDispatchRecorder,
    VoiceCaptureFakeHotkey,
    VoiceCaptureClock
  ) {
    let store = VoiceCaptureMemoryStore()
    let host = VoiceCaptureFakeHost()
    let context = PluginContext(manifest: VoiceCapturePlugin.manifest, host: host, store: store)
    try context.setPreference(preferences, forKey: VoiceCaptureModel.preferencesKey)
    let transcriber = VoiceCaptureFakeTranscriber()
    let permissions = VoiceCaptureFakePermissions()
    let eventKit = VoiceCaptureFakeEventKit()
    let recorder = VoiceCaptureDispatchRecorder()
    let hotkey = VoiceCaptureFakeHotkey()
    let clock = VoiceCaptureClock()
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
    return (model, context, host, transcriber, permissions, eventKit, recorder, hotkey, clock)
  }

  @Test func startTouchesZeroPermissionsAudioOrHotkeyByDefault() throws {
    let (_, _, host, transcriber, permissions, eventKit, _, hotkey, _) = try makeModel()
    #expect(permissions.state.withLock { $0.micCalls } == 0)
    #expect(permissions.state.withLock { $0.speechCalls } == 0)
    #expect(permissions.state.withLock { $0.remindersCalls } == 0)
    #expect(permissions.state.withLock { $0.calendarsCalls } == 0)
    #expect(transcriber.state.withLock { $0.transcribeCalls } == 0)
    #expect(eventKit.state.withLock { $0.reminders.isEmpty && $0.events.isEmpty })
    #expect(hotkey.registerCalls == 0)
    #expect(host.commands.contains { $0.key == "voice.capture" })
  }

  @Test func optInHotkeyRegistersHandlesConflictAndUnregistersOnStop() throws {
    var prefs = VoiceCapturePreferences()
    prefs.hotkeyEnabled = true
    let (model, _, _, _, _, _, _, hotkey, _) = try makeModel(preferences: prefs)
    #expect(hotkey.registerCalls == 1)
    #expect(model.isHotkeyRegistered)
    #expect(!model.hotkeyConflict)

    model.stop()
    #expect(hotkey.unregisterCalls == 1)
    #expect(!model.isHotkeyRegistered)

    let (conflictModel, _, _, _, _, _, _, conflictHotkey, _) = try makeModel()
    conflictHotkey.shouldSucceed = false
    conflictModel.preferences.hotkeyEnabled = true
    #expect(conflictModel.hotkeyConflict)
    #expect(!conflictModel.isHotkeyRegistered)
  }

  @Test func disabledPluginIsNeverInstantiated() throws {
    let store = VoiceCaptureMemoryStore()
    let hub = NotchHub(store: store)
    hub.settings.setEnabled(false, for: VoiceCapturePlugin.manifest.id)
    var instantiated = false
    try hub.plugins.register(VoiceCapturePlugin.self) {
      instantiated = true
      return VoiceCapturePlugin(makeServices: {
        VoiceCapturePlugin.Services(
          transcriber: VoiceCaptureFakeTranscriber(),
          intentParser: VoiceCaptureFakeParser(),
          permissions: VoiceCaptureFakePermissions(),
          eventKit: VoiceCaptureFakeEventKit(),
          dispatcher: .unavailable,
          hotkey: VoiceCaptureFakeHotkey(),
          time: VoiceCaptureClock().timeSource
        )
      })
    }
    #expect(!instantiated)
    #expect(hub.plugins.activePlugin(VoiceCapturePlugin.manifest.id) == nil)
  }

  @Test func unavailableModelFailsBeforePromptingMicrophone() throws {
    let (model, _, _, transcriber, permissions, _, _, _, _) = try makeModel()
    transcriber.state.withLock { $0.availability = .modelUnavailable(locale: "pl-PL") }
    model.beginCapture()
    #expect(model.phase == .failed(.onDeviceModelUnavailable(locale: "pl-PL")))
    #expect(permissions.state.withLock { $0.micCalls } == 0)
    #expect(permissions.state.withLock { $0.speechCalls } == 0)
  }

  @Test func permissionDeniedPathsStopImmediately() async throws {
    let (micModel, _, _, micTranscriber, micPerms, _, _, _, _) = try makeModel()
    micPerms.state.withLock { $0.micGranted = false }
    micModel.beginCapture()
    await waitUntil { micModel.phase == .failed(.microphoneDenied) }
    #expect(micPerms.state.withLock { $0.speechCalls } == 0)
    #expect(micTranscriber.state.withLock { $0.transcribeCalls } == 0)

    let (speechModel, _, _, speechTranscriber, speechPerms, _, _, _, _) = try makeModel()
    speechPerms.state.withLock { $0.speechGranted = false }
    speechModel.beginCapture()
    await waitUntil { speechModel.phase == .failed(.speechRecognitionDenied) }
    #expect(speechTranscriber.state.withLock { $0.transcribeCalls } == 0)

    // Whisper engine skips Speech Recognition permission entirely.
    var whisperPrefs = VoiceCapturePreferences()
    whisperPrefs.engine = .whisperCpp
    let (whisperModel, _, _, _, whisperPerms, _, _, _, _) = try makeModel(preferences: whisperPrefs)
    whisperModel.beginCapture()
    await waitUntil {
      if case .completed = whisperModel.phase { return true }
      return false
    }
    #expect(whisperPerms.state.withLock { $0.micCalls } == 1)
    #expect(whisperPerms.state.withLock { $0.speechCalls } == 0)
  }

  @Test func stopMidPermissionPromptAndMidCaptureCleansUpSynchronously() async throws {
    let (model, _, host, transcriber, permissions, _, _, _, _) = try makeModel()
    permissions.state.withLock { $0.holdMicPrompt = true }
    model.beginCapture()
    await waitUntil { permissions.state.withLock { $0.pendingMic != nil } }

    model.stop()
    #expect(model.phase == .idle)
    #expect(host.commands.isEmpty)
    #expect(host.activities.isEmpty)
    #expect(transcriber.state.withLock { $0.stopCalls } == 1)

    // Late permission grant after stop() must be silently ignored.
    permissions.resolvePendingMic(true)
    await Task.yield()
    #expect(model.phase == .idle)
    #expect(transcriber.state.withLock { $0.transcribeCalls } == 0)
  }

  @Test func shortcutWhileAwaitingConfirmationDoesNotBypassGate() async throws {
    let (model, _, _, _, _, _, recorder, _, _) = try makeModel()
    let parser = VoiceCaptureFakeParser()
    _ = parser
    model.stop()

    let store = VoiceCaptureMemoryStore()
    let host = VoiceCaptureFakeHost()
    let context = PluginContext(manifest: VoiceCapturePlugin.manifest, host: host, store: store)
    let transcriber = VoiceCaptureFakeTranscriber()
    transcriber.state.withLock { $0.result = .success("Save current tab") }
    let hotkey = VoiceCaptureFakeHotkey()
    let m2 = VoiceCaptureModel(
      context: context,
      transcriber: transcriber,
      intentParser: VoiceCaptureFakeParser(),
      permissions: VoiceCaptureFakePermissions(),
      eventKit: VoiceCaptureFakeEventKit(),
      dispatcher: recorder.dispatcher,
      hotkey: hotkey,
      time: VoiceCaptureClock().timeSource
    )
    m2.beginCapture()
    await waitUntil {
      if case .awaitingConfirmation = m2.phase { return true }
      return false
    }

    m2.triggerFromShortcut()
    #expect(recorder.bookmarkCalls == 0)
    if case .awaitingConfirmation = m2.phase {
      // Expected: still awaiting explicit confirm().
    } else {
      Issue.record("Shortcut must not bypass confirmation gate")
    }
  }
}
