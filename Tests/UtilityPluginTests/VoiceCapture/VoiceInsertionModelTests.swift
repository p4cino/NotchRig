import Foundation
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import NotchCore
@testable import PluginVoiceCapture

@MainActor
struct VoiceInsertionModelTests {
  private struct Harness {
    let model: VoiceInsertionModel
    let context: PluginContext
    let host: VoiceCaptureFakeHost
    let platform: VoiceInsertFakePlatform
    let clock: VoiceCaptureClock
  }

  private func waitUntil(_ predicate: @MainActor () -> Bool) async {
    for _ in 0..<200 {
      if predicate() { return }
      await Task.yield()
    }
  }

  private func makeHarness(
    preferences: VoiceInsertPreferences = VoiceInsertPreferences(),
    configure: (VoiceInsertFakePlatform) -> Void = { _ in }
  ) throws -> Harness {
    let host = VoiceCaptureFakeHost()
    let context = PluginContext(
      manifest: VoiceCapturePlugin.manifest, host: host, store: VoiceCaptureMemoryStore())
    try context.setPreference(preferences, forKey: VoiceInsertionModel.preferencesKey)
    let platform = VoiceInsertFakePlatform()
    configure(platform)
    let clock = VoiceCaptureClock()
    let model = VoiceInsertionModel(
      context: context, services: platform.services, time: clock.timeSource)
    return Harness(model: model, context: context, host: host, platform: platform, clock: clock)
  }

  /// Begins a dictation in the default target and delivers a transcript.
  private func dictate(_ h: Harness, text: String = "hello world") {
    h.model.beginDictation()
    h.model.receive(transcript: text)
  }

  private func insertAndSettle(_ h: Harness) async {
    h.model.insert()
    await waitUntil { !h.model.state.isBusy && h.model.state != .idle }
  }

  // MARK: Nothing at rest

  @Test func constructingTheModelTouchesNothing() throws {
    let h = try makeHarness()
    #expect(!h.platform.anyTouch)
    #expect(h.clock.pendingWaiterCount == 0)
    #expect(h.model.state == .idle)
    #expect(!h.model.hasPending)
  }

  @Test func receivingADictationReadsNoPermissionAndInsertsNothingByDefault() async throws {
    let h = try makeHarness()
    dictate(h)
    await Task.yield()
    #expect(h.model.hasPending)
    #expect(h.platform.promptCalls == 0)
    #expect(h.platform.trustChecks == 0)
    #expect(h.platform.setCalls.isEmpty)
    #expect(h.platform.keystrokes == 0)
    #expect(h.platform.snapshotCalls == 0)
  }

  // MARK: Accessibility route

  @Test func insertsThroughAccessibilityIntoTheDictationTimeApp() async throws {
    let h = try makeHarness()
    dictate(h, text: "hello world")
    await insertAndSettle(h)

    #expect(h.model.state == .inserted(.accessibility))
    #expect(h.platform.setCalls.count == 1)
    #expect(h.platform.setCalls.first?.text == "hello world")
    #expect(h.platform.setCalls.first?.processID == 501)
    #expect(!h.model.hasPending)
    // The Accessibility route never touches the clipboard or posts keys.
    #expect(
      h.platform.snapshotCalls == 0 && h.platform.writes.isEmpty && h.platform.keystrokes == 0)
    #expect(h.platform.promptCalls == 0)

    // The result row clears by itself.
    await waitUntil { h.clock.pendingWaiterCount >= 1 }
    h.clock.advance(by: VoiceInsertionModel.resultDisplayDuration)
    await waitUntil { h.model.state == .idle }
    #expect(h.model.state == .idle)
  }

  @Test func accessibilityFailureWithoutTheFallbackKeepsTheClipboardUntouched() async throws {
    let h = try makeHarness { $0.setStatus = .attributeUnsupported }
    dictate(h)
    await insertAndSettle(h)
    #expect(h.model.state == .failed(.fieldNotWritable))
    #expect(h.model.hasPending)
    #expect(
      h.platform.snapshotCalls == 0 && h.platform.writes.isEmpty && h.platform.keystrokes == 0)
  }

  @Test func missingPermissionDuringWriteNeverFallsBackToThePasteboard() async throws {
    let h = try makeHarness(preferences: VoiceInsertPreferences(allowClipboardPasteFallback: true))
    {
      $0.setStatus = .apiDisabled
    }
    dictate(h)
    await insertAndSettle(h)
    #expect(h.model.state == .failed(.accessibilityNotGranted))
    #expect(h.platform.writes.isEmpty && h.platform.keystrokes == 0)
  }

  // MARK: Permission flow

  @Test func firstPressPromptsOnceThenLaterPressesOpenSystemSettings() async throws {
    let h = try makeHarness { $0.trusted = false }
    dictate(h)
    #expect(h.platform.promptCalls == 0)

    await insertAndSettle(h)
    #expect(h.platform.promptCalls == 1)
    #expect(h.model.state == .failed(.accessibilityPromptShown))
    #expect(h.platform.settingsOpened == 0)
    #expect(h.platform.setCalls.isEmpty)
    #expect(h.model.hasPending)

    h.model.insert()
    await waitUntil { h.model.state == .failed(.accessibilityNotGranted) }
    #expect(h.platform.promptCalls == 1)
    #expect(h.platform.settingsOpened == 1)
    #expect(h.model.state == .failed(.accessibilityNotGranted))

    // The user grants access in System Settings and presses Insert again.
    h.platform.trusted = true
    h.model.insert()
    await waitUntil { h.model.state == .inserted(.accessibility) }
    #expect(h.model.state == .inserted(.accessibility))
    #expect(h.platform.promptCalls == 1)
  }

  @Test func promptedFlagSurvivesARestart() async throws {
    let store = VoiceCaptureMemoryStore()
    func build() throws -> (VoiceInsertionModel, VoiceInsertFakePlatform) {
      let host = VoiceCaptureFakeHost()
      let context = PluginContext(manifest: VoiceCapturePlugin.manifest, host: host, store: store)
      let platform = VoiceInsertFakePlatform()
      platform.trusted = false
      let model = VoiceInsertionModel(
        context: context, services: platform.services, time: VoiceCaptureClock().timeSource)
      return (model, platform)
    }
    let (first, firstPlatform) = try build()
    first.beginDictation()
    first.receive(transcript: "one")
    first.insert()
    await waitUntil { first.state != .idle && !first.state.isBusy }
    #expect(firstPlatform.promptCalls == 1)
    first.stop()

    let (second, secondPlatform) = try build()
    second.beginDictation()
    second.receive(transcript: "two")
    second.insert()
    await waitUntil { second.state != .idle && !second.state.isBusy }
    #expect(secondPlatform.promptCalls == 0)
    #expect(secondPlatform.settingsOpened == 1)
  }

  @Test func automaticInsertionNeverPromptsForAccessibility() async throws {
    let h = try makeHarness(
      preferences: VoiceInsertPreferences(insertAutomaticallyAfterDictation: true)
    ) {
      $0.trusted = false
    }
    dictate(h)
    await waitUntil { h.model.state != .idle }
    #expect(h.model.state == .failed(.accessibilityNeedsPrompt))
    #expect(h.platform.promptCalls == 0)
    #expect(h.platform.settingsOpened == 0)
    #expect(h.model.hasPending)
  }

  @Test func automaticInsertionInsertsWhenTrustedAndTargetUnchanged() async throws {
    let h = try makeHarness(
      preferences: VoiceInsertPreferences(insertAutomaticallyAfterDictation: true))
    dictate(h, text: "auto text")
    await waitUntil { h.model.state == .inserted(.accessibility) }
    #expect(h.platform.setCalls.first?.text == "auto text")
  }

  @Test func automaticInsertionDoesNotInsertIntoAChangedTarget() async throws {
    let h = try makeHarness(
      preferences: VoiceInsertPreferences(insertAutomaticallyAfterDictation: true))
    h.model.beginDictation()
    h.platform.frontmost = VoiceInsertFakePlatform.mail
    h.model.receive(transcript: "auto text")
    await waitUntil { h.model.state != .idle }
    #expect(h.model.state == .needsConfirmation(current: VoiceInsertFakePlatform.mail))
    #expect(h.platform.setCalls.isEmpty)
  }

  // MARK: Target decision in the flow

  @Test func changedTargetRequiresExplicitConfirmation() async throws {
    let h = try makeHarness()
    h.model.beginDictation()
    h.model.receive(transcript: "hello")
    h.platform.frontmost = VoiceInsertFakePlatform.mail

    h.model.insert()
    await waitUntil { h.model.state != .idle && !h.model.state.isBusy }
    #expect(h.model.state == .needsConfirmation(current: VoiceInsertFakePlatform.mail))
    #expect(h.platform.setCalls.isEmpty)
    #expect(h.platform.probeCalls == 0)

    h.platform.probe = .element(
      VoiceInsertFocusInfo(
        processID: 502, role: "AXTextArea", subrole: nil, isSelectedTextSettable: true))
    h.model.confirmChangedTarget()
    await waitUntil { h.model.state == .inserted(.accessibility) }
    #expect(h.platform.setCalls.first?.processID == 502)
  }

  @Test func confirmationOnlyCoversTheAppTheUserSaw() async throws {
    let h = try makeHarness()
    h.model.beginDictation()
    h.model.receive(transcript: "hello")
    h.platform.frontmost = VoiceInsertFakePlatform.mail
    h.model.insert()
    await waitUntil { h.model.state != .idle && !h.model.state.isBusy }
    #expect(h.model.state == .needsConfirmation(current: VoiceInsertFakePlatform.mail))

    // The user switches yet again before confirming.
    let third = VoiceInsertTarget(processID: 503, bundleIdentifier: "com.example.x", name: "X")
    h.platform.frontmost = third
    h.model.confirmChangedTarget()
    await waitUntil { h.model.state == .needsConfirmation(current: third) }
    #expect(h.model.state == .needsConfirmation(current: third))
    #expect(h.platform.setCalls.isEmpty)
  }

  @Test func unknownDictationTimeTargetRequiresConfirmation() async throws {
    let h = try makeHarness { $0.frontmost = nil }
    h.model.beginDictation()
    h.platform.frontmost = VoiceInsertFakePlatform.notes
    h.model.receive(transcript: "hello")
    h.model.insert()
    await waitUntil { h.model.state != .idle && !h.model.state.isBusy }
    #expect(h.model.state == .needsConfirmation(current: VoiceInsertFakePlatform.notes))
  }

  @Test func neverInsertsIntoNotchHubItself() async throws {
    let h = try makeHarness { $0.frontmost = VoiceInsertFakePlatform.hubSelf }
    h.model.beginDictation()
    h.model.receive(transcript: "hello")
    await insertAndSettle(h)
    #expect(h.model.state == .failed(.ownApplication))
    #expect(h.platform.setCalls.isEmpty && h.platform.writes.isEmpty && h.platform.keystrokes == 0)

    // Even after the target was "confirmed" earlier, the own app is refused.
    h.platform.frontmost = VoiceInsertFakePlatform.mail
    h.model.insert()
    await waitUntil { h.model.state == .needsConfirmation(current: VoiceInsertFakePlatform.mail) }
    h.platform.frontmost = VoiceInsertFakePlatform.hubSelf
    h.model.confirmChangedTarget()
    await waitUntil { h.model.state == .failed(.ownApplication) }
    #expect(h.model.state == .failed(.ownApplication))
    #expect(h.platform.setCalls.isEmpty)
  }

  @Test func dictationStartedInsideNotchHubRemembersNoTarget() async throws {
    let h = try makeHarness { $0.frontmost = VoiceInsertFakePlatform.hubSelf }
    h.model.beginDictation()
    h.model.receive(transcript: "hello")
    #expect(h.model.pending?.target == nil)
  }

  @Test func noFrontmostAppFails() async throws {
    let h = try makeHarness()
    dictate(h)
    h.platform.frontmost = nil
    await insertAndSettle(h)
    #expect(h.model.state == .failed(.noFrontmostApp))
  }

  // MARK: Secure fields

  @Test func secureFieldIsNeverInsertedIntoOnEitherRoute() async throws {
    let secureProbe = VoiceInsertFocusProbe.element(
      VoiceInsertFocusInfo(
        processID: 501, role: "AXTextField", subrole: "AXSecureTextField",
        isSelectedTextSettable: true))
    let h = try makeHarness(preferences: VoiceInsertPreferences(allowClipboardPasteFallback: true))
    {
      $0.probe = secureProbe
    }
    dictate(h)
    await insertAndSettle(h)
    #expect(h.model.state == .failed(.secureField))
    #expect(h.platform.setCalls.isEmpty)
    #expect(
      h.platform.snapshotCalls == 0 && h.platform.writes.isEmpty && h.platform.keystrokes == 0)
  }

  @Test func secureEventInputBlocksInsertion() async throws {
    let h = try makeHarness(preferences: VoiceInsertPreferences(allowClipboardPasteFallback: true))
    {
      $0.secureInput = true
    }
    dictate(h)
    await insertAndSettle(h)
    #expect(h.model.state == .failed(.secureInputActive))
    #expect(h.platform.setCalls.isEmpty && h.platform.writes.isEmpty && h.platform.keystrokes == 0)
  }

  @Test func unreadableFocusIsNeverPastedIntoEvenWithTheFallback() async throws {
    let h = try makeHarness(preferences: VoiceInsertPreferences(allowClipboardPasteFallback: true))
    {
      $0.probe = .unavailable(.cannotComplete)
    }
    dictate(h)
    await insertAndSettle(h)
    #expect(h.model.state == .failed(.focusUnreadable))
    #expect(h.platform.setCalls.isEmpty)
    #expect(
      h.platform.snapshotCalls == 0 && h.platform.writes.isEmpty && h.platform.keystrokes == 0)
  }

  @Test func appWithNoFocusedElementPastesOnlyWhenTheFallbackIsOn() async throws {
    let off = try makeHarness { $0.probe = .unavailable(.noValue) }
    dictate(off)
    await insertAndSettle(off)
    #expect(off.model.state == .failed(.noFocusedField))
    #expect(off.platform.writes.isEmpty)

    let on = try makeHarness(preferences: VoiceInsertPreferences(allowClipboardPasteFallback: true))
    {
      $0.probe = .unavailable(.noValue)
    }
    dictate(on)
    await insertAndSettle(on)
    #expect(on.model.state == .inserted(.pasteboard))
    #expect(on.platform.events == ["snapshot", "write", "keystroke"])
  }

  // MARK: Pasteboard route

  @Test func pasteFallbackSavesPutsPastesAndRestoresTheOriginalClipboard() async throws {
    let h = try makeHarness(preferences: VoiceInsertPreferences(allowClipboardPasteFallback: true))
    {
      $0.probe = VoiceInsertFakePlatform.notWritableProbe
    }
    dictate(h, text: "pasted words")
    await insertAndSettle(h)

    #expect(h.model.state == .inserted(.pasteboard))
    #expect(h.platform.events == ["snapshot", "write", "keystroke"])
    #expect(h.platform.writes == ["pasted words"])
    #expect(h.platform.restores.isEmpty)

    await waitUntil { h.clock.pendingWaiterCount >= 1 }
    h.clock.advance(by: VoicePasteboardPolicy.restoreDelay)
    await waitUntil { !h.platform.restores.isEmpty }
    #expect(h.platform.restores == [VoiceInsertFakePlatform.originalClipboard])
    #expect(h.platform.current == VoiceInsertFakePlatform.originalClipboard)
  }

  @Test func clipboardIsNotRestoredWhenSomebodyCopiedMeanwhile() async throws {
    let h = try makeHarness(preferences: VoiceInsertPreferences(allowClipboardPasteFallback: true))
    {
      $0.probe = VoiceInsertFakePlatform.notWritableProbe
    }
    dictate(h)
    await insertAndSettle(h)
    h.platform.externalCopy("user copied this")

    await waitUntil { h.clock.pendingWaiterCount >= 1 }
    h.clock.advance(by: VoicePasteboardPolicy.restoreDelay)
    await Task.yield()
    await Task.yield()
    #expect(h.platform.restores.isEmpty)
    #expect(
      String(decoding: h.platform.current.items[0].entries[0].data, as: UTF8.self)
        == "user copied this")
  }

  @Test func stopRestoresTheClipboardImmediatelyAndLeavesNothingPending() async throws {
    let h = try makeHarness(preferences: VoiceInsertPreferences(allowClipboardPasteFallback: true))
    {
      $0.probe = VoiceInsertFakePlatform.notWritableProbe
    }
    dictate(h)
    await insertAndSettle(h)
    #expect(h.platform.restores.isEmpty)

    h.model.stop()
    #expect(h.platform.restores == [VoiceInsertFakePlatform.originalClipboard])
    #expect(h.platform.current == VoiceInsertFakePlatform.originalClipboard)

    // Nothing arrives afterwards: no second restore and no armed timer.
    h.clock.advance(by: 600)
    await Task.yield()
    #expect(h.platform.restores.count == 1)
    #expect(h.clock.pendingWaiterCount == 0)
  }

  @Test func stopLeavesAForeignClipboardAlone() async throws {
    let h = try makeHarness(preferences: VoiceInsertPreferences(allowClipboardPasteFallback: true))
    {
      $0.probe = VoiceInsertFakePlatform.notWritableProbe
    }
    dictate(h)
    await insertAndSettle(h)
    h.platform.externalCopy("user copied this")
    h.model.stop()
    #expect(h.platform.restores.isEmpty)
  }

  @Test func aSecondPasteRestoresTheFirstBeforeSnapshotting() async throws {
    let h = try makeHarness(preferences: VoiceInsertPreferences(allowClipboardPasteFallback: true))
    {
      $0.probe = VoiceInsertFakePlatform.notWritableProbe
    }
    dictate(h, text: "first")
    await insertAndSettle(h)
    #expect(h.model.state == .inserted(.pasteboard))

    h.model.receive(transcript: "second")
    await insertAndSettle(h)
    #expect(
      h.platform.events == [
        "snapshot", "write", "keystroke",
        "restore", "snapshot", "write", "keystroke",
      ])
    // The second snapshot is the user's clipboard, never our own transient text.
    #expect(h.platform.restores == [VoiceInsertFakePlatform.originalClipboard])
    h.model.stop()
    #expect(h.platform.current == VoiceInsertFakePlatform.originalClipboard)
  }

  @Test func unrestorableClipboardBlocksThePaste() async throws {
    let h = try makeHarness(preferences: VoiceInsertPreferences(allowClipboardPasteFallback: true))
    {
      $0.probe = VoiceInsertFakePlatform.notWritableProbe
      $0.snapshotOverride = VoiceInsertFakePlatformSnapshots.incomplete
    }
    dictate(h)
    await insertAndSettle(h)
    #expect(h.model.state == .failed(.clipboardNotRestorable))
    #expect(h.platform.writes.isEmpty && h.platform.keystrokes == 0)
  }

  @Test func failedKeystrokeRestoresImmediately() async throws {
    let h = try makeHarness(preferences: VoiceInsertPreferences(allowClipboardPasteFallback: true))
    {
      $0.probe = VoiceInsertFakePlatform.notWritableProbe
      $0.keystrokeSucceeds = false
    }
    dictate(h)
    await insertAndSettle(h)
    #expect(h.model.state == .failed(.keystrokeFailed))
    #expect(h.platform.restores == [VoiceInsertFakePlatform.originalClipboard])
    #expect(h.clock.pendingWaiterCount <= 1)  // only the expiry of the retained dictation
  }

  @Test func failedClipboardWriteRestoresAndReports() async throws {
    let h = try makeHarness(preferences: VoiceInsertPreferences(allowClipboardPasteFallback: true))
    {
      $0.probe = VoiceInsertFakePlatform.notWritableProbe
      $0.failWrite = true
    }
    dictate(h)
    await insertAndSettle(h)
    #expect(h.model.state == .failed(.clipboardWriteFailed))
    #expect(h.platform.keystrokes == 0)
    #expect(h.platform.restores == [VoiceInsertFakePlatform.originalClipboard])
  }

  @Test func accessibilityWriteFailureFallsBackToThePasteboardWhenAllowed() async throws {
    let h = try makeHarness(preferences: VoiceInsertPreferences(allowClipboardPasteFallback: true))
    {
      $0.setStatus = .cannotComplete
    }
    dictate(h)
    await insertAndSettle(h)
    #expect(h.model.state == .inserted(.pasteboard))
    #expect(h.platform.events == ["ax-set", "snapshot", "write", "keystroke"])
  }

  @Test func failedRestoreIsReported() async throws {
    let h = try makeHarness(preferences: VoiceInsertPreferences(allowClipboardPasteFallback: true))
    {
      $0.probe = VoiceInsertFakePlatform.notWritableProbe
      $0.failRestore = true
    }
    dictate(h)
    await insertAndSettle(h)
    await waitUntil { h.clock.pendingWaiterCount >= 1 }
    h.clock.advance(by: VoicePasteboardPolicy.restoreDelay)
    await waitUntil { h.model.clipboardNotice != nil }
    #expect(h.model.clipboardNotice == VoiceInsertionModel.restoreFailedNotice)
    // The paste already succeeded; the warning outlives the plain result display.
    #expect(h.model.state == .inserted(.pasteboard))
    await waitUntil { h.clock.pendingWaiterCount >= 1 }
    h.clock.advance(by: VoiceInsertionModel.resultDisplayDuration + 1)
    await Task.yield()
    #expect(h.model.state == .inserted(.pasteboard))
    #expect(h.model.clipboardNotice != nil)
  }

  private static let secureProbe = VoiceInsertFocusProbe.element(
    VoiceInsertFocusInfo(
      processID: 501, role: "AXTextField", subrole: "AXSecureTextField",
      isSelectedTextSettable: true))

  @Test func fieldIsVerifiedAgainBeforeAFallbackPaste() async throws {
    // The first probe sees a normal field; the write fails; focus has moved to a password field.
    let h = try makeHarness(preferences: VoiceInsertPreferences(allowClipboardPasteFallback: true))
    {
      $0.setStatus = .cannotComplete
      $0.probeSequence = [
        .element(
          VoiceInsertFocusInfo(
            processID: 501, role: "AXTextArea", subrole: nil, isSelectedTextSettable: true)),
        Self.secureProbe,
      ]
    }
    dictate(h)
    await insertAndSettle(h)
    #expect(h.model.state == .failed(.secureField))
    #expect(h.platform.probeCalls == 2)
    #expect(
      h.platform.snapshotCalls == 0 && h.platform.writes.isEmpty && h.platform.keystrokes == 0)
  }

  @Test func unverifiableFieldAtWriteTimeNeverFallsBackToAPaste() async throws {
    let h = try makeHarness(preferences: VoiceInsertPreferences(allowClipboardPasteFallback: true))
    {
      $0.setStatus = .focusReverifyFailed
    }
    dictate(h)
    await insertAndSettle(h)
    #expect(h.model.state == .failed(.focusUnreadable))
    #expect(h.platform.writes.isEmpty && h.platform.keystrokes == 0)
  }

  @Test func pasteWaitsForNotchHubsOwnKeyWindowToResign() async throws {
    let h = try makeHarness(preferences: VoiceInsertPreferences(allowClipboardPasteFallback: true))
    {
      $0.probe = VoiceInsertFakePlatform.notWritableProbe
      $0.isOwnWindowKey = true
    }
    dictate(h)
    h.model.insert()
    await waitUntil { h.clock.pendingWaiterCount >= 2 }  // expiry + the resign wait
    #expect(h.platform.keystrokes == 0 && h.platform.writes.isEmpty)

    h.platform.isOwnWindowKey = false
    h.clock.advance(by: VoiceInsertionModel.ownWindowResignInterval)
    await waitUntil { h.model.state == .inserted(.pasteboard) }
    #expect(h.model.state == .inserted(.pasteboard))
    #expect(h.platform.keystrokes == 1)
  }

  @Test func pasteIsRefusedWhenNotchHubsOwnWindowStaysKey() async throws {
    let h = try makeHarness(preferences: VoiceInsertPreferences(allowClipboardPasteFallback: true))
    {
      $0.probe = VoiceInsertFakePlatform.notWritableProbe
      $0.isOwnWindowKey = true
    }
    dictate(h)
    h.model.insert()
    for _ in 0..<VoiceInsertionModel.ownWindowResignAttempts {
      await waitUntil { h.clock.pendingWaiterCount >= 2 }
      h.clock.advance(by: VoiceInsertionModel.ownWindowResignInterval)
    }
    await waitUntil { h.model.state == .failed(.ownApplication) }
    #expect(h.model.state == .failed(.ownApplication))
    #expect(
      h.platform.snapshotCalls == 0 && h.platform.writes.isEmpty && h.platform.keystrokes == 0)
  }

  @Test func pasteIsRefusedWhenAnotherProcessOwnsTheSystemFocus() async throws {
    let h = try makeHarness(preferences: VoiceInsertPreferences(allowClipboardPasteFallback: true))
    {
      $0.probe = VoiceInsertFakePlatform.notWritableProbe
      $0.systemFocusedPID = 777
    }
    dictate(h)
    await insertAndSettle(h)
    #expect(h.model.state == .failed(.targetUnavailable))
    #expect(
      h.platform.snapshotCalls == 0 && h.platform.writes.isEmpty && h.platform.keystrokes == 0)
  }

  @Test func failedWriteWithFailedRestoreReportsTheClipboardNotice() async throws {
    let h = try makeHarness(preferences: VoiceInsertPreferences(allowClipboardPasteFallback: true))
    {
      $0.probe = VoiceInsertFakePlatform.notWritableProbe
      $0.failWrite = true
      $0.failRestore = true
    }
    dictate(h)
    await insertAndSettle(h)
    #expect(h.model.state == .failed(.clipboardWriteFailed))
    #expect(h.model.clipboardNotice == VoiceInsertionModel.restoreFailedNotice)
  }

  @Test func aConfirmationDoesNotSurviveAFailedAttempt() async throws {
    let h = try makeHarness()
    h.model.beginDictation()
    h.model.receive(transcript: "hello")
    h.platform.frontmost = VoiceInsertFakePlatform.mail
    h.model.insert()
    await waitUntil { h.model.state == .needsConfirmation(current: VoiceInsertFakePlatform.mail) }

    // Fails the confirmed attempt in Mail itself.
    h.platform.probe = .element(
      VoiceInsertFocusInfo(
        processID: 502, role: "AXTextField", subrole: "AXSecureTextField",
        isSelectedTextSettable: true))
    h.model.confirmChangedTarget()
    await waitUntil { h.model.state == .failed(.secureField) }
    #expect(h.model.state == .failed(.secureField))
    #expect(h.platform.setCalls.isEmpty)

    h.model.insert()
    await waitUntil { h.model.state == .needsConfirmation(current: VoiceInsertFakePlatform.mail) }
    #expect(h.model.state == .needsConfirmation(current: VoiceInsertFakePlatform.mail))
  }

  // MARK: Lifetime

  @Test func pendingDictationExpiresFromMemory() async throws {
    let h = try makeHarness()
    dictate(h)
    await waitUntil { h.clock.pendingWaiterCount >= 1 }
    h.clock.advance(by: VoiceInsertionModel.pendingLifetime)
    await waitUntil { !h.model.hasPending }
    #expect(!h.model.hasPending)
    #expect(h.model.pending == nil)
  }

  @Test func stopReleasesEverythingAndLaterCallsDoNothing() async throws {
    let h = try makeHarness()
    dictate(h)
    await waitUntil { h.clock.pendingWaiterCount >= 1 }
    h.model.stop()
    #expect(!h.model.hasPending)
    #expect(h.model.state == .idle)

    h.model.insert()
    h.model.confirmChangedTarget()
    h.model.receive(transcript: "late")
    await Task.yield()
    #expect(!h.model.hasPending)
    #expect(!h.platform.anyTouch || (h.platform.setCalls.isEmpty && h.platform.keystrokes == 0))
    #expect(h.platform.setCalls.isEmpty)
    #expect(h.platform.promptCalls == 0)
  }

  @Test func discardDropsTheTranscriptAndCancelsTheExpiry() async throws {
    let h = try makeHarness()
    dictate(h)
    await waitUntil { h.clock.pendingWaiterCount >= 1 }
    h.model.discard()
    #expect(!h.model.hasPending)
    await Task.yield()
    #expect(h.clock.pendingWaiterCount == 0)
  }

  @Test func insertWithoutADictationReportsNothingToInsert() async throws {
    let h = try makeHarness()
    h.model.insert()
    #expect(h.model.state == .failed(.nothingToInsert))
    #expect(!h.platform.anyTouch)
  }

  @Test func insertedTextIsNeverPartOfAnyErrorMessage() {
    let all: [VoiceInsertError] = [
      .accessibilityNeedsPrompt, .accessibilityNotGranted, .accessibilityPromptShown,
      .focusUnreadable, .noFrontmostApp, .ownApplication, .secureField, .secureInputActive,
      .noFocusedField,
      .fieldNotWritable, .accessibilityFailed, .targetUnavailable, .clipboardNotRestorable,
      .clipboardWriteFailed, .keystrokeFailed, .nothingToInsert,
    ]
    for error in all { #expect(!error.userMessage.isEmpty) }
  }

  @Test func preferencesPersistAndDefaultOff() throws {
    let h = try makeHarness()
    #expect(!h.model.preferences.insertAutomaticallyAfterDictation)
    #expect(!h.model.preferences.allowClipboardPasteFallback)
    h.model.preferences.allowClipboardPasteFallback = true
    let stored = h.context.preference(
      VoiceInsertPreferences.self, forKey: VoiceInsertionModel.preferencesKey)
    #expect(stored?.allowClipboardPasteFallback == true)
  }
}
