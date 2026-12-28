import Foundation
import Testing

@testable import PluginVoiceCapture

struct VoiceInsertLogicTests {
  private let notes = VoiceInsertTarget(
    processID: 501, bundleIdentifier: "com.example.notes", name: "Notes")
  private let mail = VoiceInsertTarget(
    processID: 502, bundleIdentifier: "com.example.mail", name: "Mail")
  private let hub = VoiceInsertTarget(
    processID: 1, bundleIdentifier: "dev.notchhub.app", name: "Notch Hub")
  private let own = VoiceInsertOwnIdentity(processID: 1, bundleIdentifier: "dev.notchhub.app")

  // MARK: Manifest

  @MainActor @Test func manifestDeclaresAccessibilityForTheInsertion() {
    #expect(VoiceCapturePlugin.manifest.permissions.contains(.accessibility))
  }

  // MARK: Target decision

  @Test func sameAppProceeds() {
    let decision = VoiceInsertTargetPolicy.evaluate(
      remembered: notes, current: notes, own: own, confirmed: nil)
    #expect(decision == .proceed(notes))
  }

  @Test func changedAppRequiresConfirmation() {
    let decision = VoiceInsertTargetPolicy.evaluate(
      remembered: notes, current: mail, own: own, confirmed: nil)
    #expect(decision == .requiresConfirmation(current: mail))
  }

  @Test func confirmedAppProceedsButAnotherChangeAsksAgain() {
    #expect(
      VoiceInsertTargetPolicy.evaluate(remembered: notes, current: mail, own: own, confirmed: mail)
        == .proceed(mail))
    let third = VoiceInsertTarget(processID: 503, bundleIdentifier: "com.example.x", name: "X")
    #expect(
      VoiceInsertTargetPolicy.evaluate(remembered: notes, current: third, own: own, confirmed: mail)
        == .requiresConfirmation(current: third))
  }

  @Test func unknownRememberedTargetAlwaysRequiresConfirmation() {
    let decision = VoiceInsertTargetPolicy.evaluate(
      remembered: nil, current: notes, own: own, confirmed: nil)
    #expect(decision == .requiresConfirmation(current: notes))
  }

  @Test func ownApplicationIsRefusedEvenWhenConfirmedOrRemembered() {
    #expect(
      VoiceInsertTargetPolicy.evaluate(remembered: hub, current: hub, own: own, confirmed: hub)
        == .refuseOwnApp)
    // Matched by bundle identifier alone, for a helper process.
    let helper = VoiceInsertTarget(
      processID: 999, bundleIdentifier: "dev.notchhub.app", name: "Helper")
    #expect(
      VoiceInsertTargetPolicy.evaluate(
        remembered: notes, current: helper, own: own, confirmed: helper)
        == .refuseOwnApp)
  }

  @Test func noFrontmostAppIsReported() {
    #expect(
      VoiceInsertTargetPolicy.evaluate(remembered: notes, current: nil, own: own, confirmed: nil)
        == .noFrontmostApp)
  }

  @Test func sameBundleDifferentProcessIsADifferentTarget() {
    let relaunched = VoiceInsertTarget(
      processID: 777, bundleIdentifier: "com.example.notes", name: "Notes")
    #expect(
      VoiceInsertTargetPolicy.evaluate(
        remembered: notes, current: relaunched, own: own, confirmed: nil)
        == .requiresConfirmation(current: relaunched))
  }

  // MARK: Secure field rule

  @Test func secureFieldRule() {
    #expect(VoiceInsertFieldPolicy.isSecure(role: "AXTextField", subrole: "AXSecureTextField"))
    #expect(VoiceInsertFieldPolicy.isSecure(role: "AXSecureTextField", subrole: nil))
    #expect(VoiceInsertFieldPolicy.isSecure(role: "AXTextField", subrole: "AXPasswordField"))
    #expect(VoiceInsertFieldPolicy.isSecure(role: nil, subrole: "VendorSecureEntry"))
    #expect(!VoiceInsertFieldPolicy.isSecure(role: "AXTextField", subrole: nil))
    #expect(!VoiceInsertFieldPolicy.isSecure(role: "AXTextArea", subrole: "AXSearchField"))
    #expect(!VoiceInsertFieldPolicy.isSecure(role: nil, subrole: nil))
  }

  @Test func elementWithAnUnreadableRoleIsNeverWrittenOrPasted() {
    let unknown = VoiceInsertFocusProbe.element(
      VoiceInsertFocusInfo(processID: 501, role: nil, subrole: nil, isSelectedTextSettable: true))
    #expect(
      VoiceInsertRoutePolicy.plan(
        probe: unknown, target: notes, isSecureInputActive: false, allowPasteFallback: false)
        == .refuse(.focusUnreadable))
    #expect(
      VoiceInsertRoutePolicy.plan(
        probe: unknown, target: notes, isSecureInputActive: false, allowPasteFallback: true)
        == .refuse(.focusUnreadable))
  }

  // MARK: Route planning

  private func element(
    pid: Int32 = 501, role: String? = "AXTextArea", subrole: String? = nil, settable: Bool = true
  ) -> VoiceInsertFocusProbe {
    .element(
      VoiceInsertFocusInfo(
        processID: pid, role: role, subrole: subrole, isSelectedTextSettable: settable))
  }

  private func plan(
    _ probe: VoiceInsertFocusProbe, secureInput: Bool = false, fallback: Bool = false
  ) -> VoiceInsertRoute {
    VoiceInsertRoutePolicy.plan(
      probe: probe, target: notes, isSecureInputActive: secureInput, allowPasteFallback: fallback)
  }

  @Test func settableFieldUsesAccessibility() {
    #expect(plan(element()) == .accessibility)
    #expect(plan(element(), fallback: true) == .accessibility)
  }

  @Test func secureFieldIsRefusedOnBothRoutes() {
    let secure = element(role: "AXTextField", subrole: "AXSecureTextField")
    #expect(plan(secure) == .refuse(.secureField))
    #expect(plan(secure, fallback: true) == .refuse(.secureField))
    let secureNotSettable = element(
      role: "AXTextField", subrole: "AXSecureTextField", settable: false)
    #expect(plan(secureNotSettable, fallback: true) == .refuse(.secureField))
  }

  @Test func secureEventInputIsRefusedOnBothRoutes() {
    #expect(plan(element(), secureInput: true) == .refuse(.secureInputActive))
    #expect(
      plan(.unavailable(.noValue), secureInput: true, fallback: true) == .refuse(.secureInputActive)
    )
  }

  @Test func foreignFocusedElementIsRefused() {
    #expect(plan(element(pid: 9999), fallback: true) == .refuse(.targetUnavailable))
  }

  @Test func notWritableFieldNeedsTheOptInFallback() {
    #expect(plan(element(settable: false)) == .refuse(.fieldNotWritable))
    #expect(plan(element(settable: false), fallback: true) == .pasteboard)
  }

  @Test func unreadableFocusFallsBackOnlyWhenAllowedAndNeverForMissingPermission() {
    #expect(plan(.unavailable(.noValue)) == .refuse(.noFocusedField))
    #expect(plan(.unavailable(.noValue), fallback: true) == .pasteboard)
    #expect(plan(.unavailable(.attributeUnsupported), fallback: true) == .pasteboard)
    // A timeout or any other failure means the field was never inspected: never paste.
    #expect(plan(.unavailable(.cannotComplete)) == .refuse(.focusUnreadable))
    #expect(plan(.unavailable(.cannotComplete), fallback: true) == .refuse(.focusUnreadable))
    #expect(plan(.unavailable(.failure), fallback: true) == .refuse(.focusUnreadable))
    #expect(plan(.unavailable(.apiDisabled), fallback: true) == .refuse(.accessibilityNotGranted))
    #expect(plan(.unavailable(.invalidElement), fallback: true) == .refuse(.targetUnavailable))
  }

  // MARK: Error mapping

  @Test func axStatusCodesMapToTheirCases() {
    #expect(VoiceInsertAXStatus(rawCode: 0) == .success)
    #expect(VoiceInsertAXStatus(rawCode: -25211) == .apiDisabled)
    #expect(VoiceInsertAXStatus(rawCode: -25204) == .cannotComplete)
    #expect(VoiceInsertAXStatus(rawCode: -25205) == .attributeUnsupported)
    #expect(VoiceInsertAXStatus(rawCode: -25212) == .noValue)
    #expect(VoiceInsertAXStatus(rawCode: -25202) == .invalidElement)
    #expect(VoiceInsertAXStatus(rawCode: -1) == .other(-1))
  }

  @Test func writeErrorsMapAndOnlyRouteFailuresMayFallBack() {
    #expect(VoiceInsertErrorMapper.error(forWrite: .apiDisabled) == .accessibilityNotGranted)
    #expect(VoiceInsertErrorMapper.error(forWrite: .invalidElement) == .targetUnavailable)
    #expect(VoiceInsertErrorMapper.error(forWrite: .attributeUnsupported) == .fieldNotWritable)
    #expect(VoiceInsertErrorMapper.error(forWrite: .cannotComplete) == .accessibilityFailed)
    #expect(VoiceInsertErrorMapper.error(forWrite: .secureFieldRefused) == .secureField)

    let eligible: [VoiceInsertError] = [.noFocusedField, .fieldNotWritable, .accessibilityFailed]
    let never: [VoiceInsertError] = [
      .accessibilityNeedsPrompt, .accessibilityNotGranted, .accessibilityPromptShown,
      .focusUnreadable, .noFrontmostApp, .ownApplication, .secureField, .secureInputActive,
      .targetUnavailable,
      .clipboardNotRestorable, .clipboardWriteFailed, .keystrokeFailed, .nothingToInsert,
    ]
    for error in eligible { #expect(VoiceInsertErrorMapper.allowsPasteFallback(after: error)) }
    for error in never { #expect(!VoiceInsertErrorMapper.allowsPasteFallback(after: error)) }
  }

  @Test func onlyPermissionErrorsOfferTheSettingsLink() {
    #expect(VoiceInsertError.accessibilityNotGranted.offersAccessibilitySettings)
    #expect(VoiceInsertError.accessibilityPromptShown.offersAccessibilitySettings)
    #expect(!VoiceInsertError.secureField.offersAccessibilitySettings)
    #expect(!VoiceInsertError.accessibilityNeedsPrompt.offersAccessibilitySettings)
  }

  // MARK: Pasteboard policy

  @Test func snapshotIsRestorableOnlyWhenCompleteAndSmall() {
    #expect(VoicePasteboardPolicy.canRestore(VoiceInsertFakePlatformSnapshots.small))
    #expect(!VoicePasteboardPolicy.canRestore(VoiceInsertFakePlatformSnapshots.incomplete))
    #expect(!VoicePasteboardPolicy.canRestore(VoiceInsertFakePlatformSnapshots.huge))
    #expect(VoicePasteboardPolicy.canRestore(VoicePasteboardSnapshot(items: [], isComplete: true)))
  }

  @Test func restoreOnlyWhenNobodyChangedThePasteboard() {
    #expect(
      VoicePasteboardPolicy.restoreDecision(expectedChangeCount: 5, currentChangeCount: 5)
        == .restore)
    #expect(
      VoicePasteboardPolicy.restoreDecision(expectedChangeCount: 5, currentChangeCount: 6)
        == .leaveAlone)
  }

  @Test func pasteboardItemIsMarkedTransientAndConcealed() {
    #expect(VoicePasteboardPolicy.concealmentTypes.contains("org.nspasteboard.TransientType"))
    #expect(VoicePasteboardPolicy.concealmentTypes.contains("org.nspasteboard.ConcealedType"))
  }

  // MARK: Preferences

  @Test func preferencesAreOffByDefaultAndTolerateCorruptData() throws {
    let defaults = VoiceInsertPreferences()
    #expect(!defaults.insertAutomaticallyAfterDictation)
    #expect(!defaults.allowClipboardPasteFallback)

    let corrupt = Data(
      #"{"insertAutomaticallyAfterDictation":"yes","allowClipboardPasteFallback":7}"#.utf8)
    let decoded = try JSONDecoder().decode(VoiceInsertPreferences.self, from: corrupt)
    #expect(decoded == VoiceInsertPreferences())

    let empty = try JSONDecoder().decode(VoiceInsertPreferences.self, from: Data("{}".utf8))
    #expect(empty == VoiceInsertPreferences())
  }
}

enum VoiceInsertFakePlatformSnapshots {
  static let small = VoicePasteboardSnapshot(
    items: [
      VoicePasteboardSnapshot.Item(entries: [
        VoicePasteboardSnapshot.Entry(type: "public.utf8-plain-text", data: Data("a".utf8))
      ])
    ], isComplete: true)
  static let incomplete = VoicePasteboardSnapshot(items: small.items, isComplete: false)
  static let huge = VoicePasteboardSnapshot(
    items: [
      VoicePasteboardSnapshot.Item(entries: [
        VoicePasteboardSnapshot.Entry(
          type: "public.tiff", data: Data(count: VoicePasteboardPolicy.maxSnapshotBytes + 1))
      ])
    ], isComplete: true)
}
