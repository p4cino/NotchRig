import Foundation

@testable import PluginVoiceCapture

/// One fake for every platform seam of the insertion. It never posts a key event, never touches
/// the real pasteboard and never asks for Accessibility.
@MainActor
final class VoiceInsertFakePlatform: VoiceInsertAppProvider, VoiceInsertAccessibility,
  VoicePasteboardAccess, VoiceKeystrokePoster, VoiceInsertSettingsOpener
{
  static let notes = VoiceInsertTarget(
    processID: 501, bundleIdentifier: "com.example.notes", name: "Notes")
  static let mail = VoiceInsertTarget(
    processID: 502, bundleIdentifier: "com.example.mail", name: "Mail")
  static let hubSelf = VoiceInsertTarget(
    processID: 1, bundleIdentifier: "dev.notchhub.app", name: "Notch Hub")
  static let notWritableProbe = VoiceInsertFocusProbe.element(
    VoiceInsertFocusInfo(
      processID: 501, role: "AXWebArea", subrole: nil, isSelectedTextSettable: false))
  static let originalClipboard = VoicePasteboardSnapshot(
    items: [
      VoicePasteboardSnapshot.Item(entries: [
        VoicePasteboardSnapshot.Entry(
          type: "public.utf8-plain-text", data: Data("secret-old".utf8)),
        VoicePasteboardSnapshot.Entry(type: "public.png", data: Data([1, 2, 3])),
      ])
    ],
    isComplete: true
  )

  // App provider
  var ownIdentity = VoiceInsertOwnIdentity(processID: 1, bundleIdentifier: "dev.notchhub.app")
  var frontmost: VoiceInsertTarget? = VoiceInsertFakePlatform.notes
  var isOwnWindowKey = false
  private(set) var frontmostReads = 0

  // Accessibility
  var trusted = true
  var trustAfterPrompt = false
  private(set) var trustChecks = 0
  private(set) var promptCalls = 0
  var probe: VoiceInsertFocusProbe = .element(
    VoiceInsertFocusInfo(
      processID: 501, role: "AXTextArea", subrole: nil, isSelectedTextSettable: true))
  /// Probes returned first, in order, before `probe` applies.
  var probeSequence: [VoiceInsertFocusProbe] = []
  var setStatus: VoiceInsertAXStatus = .success
  var secureInput = false
  var systemFocusedPID: Int32?
  private(set) var probeCalls = 0
  private(set) var setCalls: [(text: String, processID: Int32)] = []

  // Pasteboard
  private(set) var changeCount = 10
  private(set) var current = VoiceInsertFakePlatform.originalClipboard
  var snapshotOverride: VoicePasteboardSnapshot?
  var failWrite = false
  var failRestore = false
  private(set) var snapshotCalls = 0
  private(set) var writes: [String] = []
  private(set) var restores: [VoicePasteboardSnapshot] = []

  // Keystrokes and settings
  var keystrokeSucceeds = true
  private(set) var keystrokes = 0
  private(set) var settingsOpened = 0

  /// Ordered log of side effects, for sequencing assertions.
  private(set) var events: [String] = []

  var anyTouch: Bool {
    frontmostReads + trustChecks + promptCalls + probeCalls + setCalls.count + snapshotCalls
      + writes.count + restores.count + keystrokes + settingsOpened > 0
  }

  var services: VoiceInsertServices {
    VoiceInsertServices(
      apps: self, accessibility: self, pasteboard: self, keystrokes: self, settings: self)
  }

  /// Simulates the user (or another app) copying something while our text is on the pasteboard.
  func externalCopy(_ text: String) {
    current = VoicePasteboardSnapshot(
      items: [
        VoicePasteboardSnapshot.Item(entries: [
          VoicePasteboardSnapshot.Entry(type: "public.utf8-plain-text", data: Data(text.utf8))
        ])
      ],
      isComplete: true)
    changeCount += 1
  }

  // MARK: VoiceInsertAppProvider

  func frontmostApplication() -> VoiceInsertTarget? {
    frontmostReads += 1
    return frontmost
  }

  // MARK: VoiceInsertAccessibility

  func isTrusted() -> Bool {
    trustChecks += 1
    return trusted
  }

  func requestTrustPrompt() -> Bool {
    promptCalls += 1
    events.append("prompt")
    if trustAfterPrompt { trusted = true }
    return trusted
  }

  func probeFocusedElement(of processID: Int32) -> VoiceInsertFocusProbe {
    probeCalls += 1
    if !probeSequence.isEmpty { return probeSequence.removeFirst() }
    return probe
  }

  func setSelectedText(_ text: String, inFocusedElementOf processID: Int32) -> VoiceInsertAXStatus {
    setCalls.append((text, processID))
    events.append("ax-set")
    return setStatus
  }

  func isSecureEventInputEnabled() -> Bool { secureInput }

  func systemFocusedProcessID() -> Int32? { systemFocusedPID }

  // MARK: VoicePasteboardAccess

  func snapshot() -> VoicePasteboardSnapshot {
    snapshotCalls += 1
    events.append("snapshot")
    return snapshotOverride ?? current
  }

  func writeTransientText(_ text: String) -> Int? {
    guard !failWrite else { return nil }
    writes.append(text)
    events.append("write")
    current = VoicePasteboardSnapshot(
      items: [
        VoicePasteboardSnapshot.Item(entries: [
          VoicePasteboardSnapshot.Entry(type: "public.utf8-plain-text", data: Data(text.utf8))
        ])
      ],
      isComplete: true)
    changeCount += 1
    return changeCount
  }

  func restore(_ snapshot: VoicePasteboardSnapshot) -> Bool {
    restores.append(snapshot)
    events.append("restore")
    guard !failRestore else { return false }
    current = snapshot
    changeCount += 1
    return true
  }

  // MARK: VoiceKeystrokePoster

  func postPasteShortcut() -> Bool {
    keystrokes += 1
    events.append("keystroke")
    return keystrokeSucceeds
  }

  // MARK: VoiceInsertSettingsOpener

  func openAccessibilitySettings() {
    settingsOpened += 1
    events.append("settings")
  }
}
