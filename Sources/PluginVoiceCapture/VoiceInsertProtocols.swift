import Foundation

// Seams between the insertion logic and the platform. The macOS implementations live in
// `macOS/VoiceInsertSystem*.swift`; tests replace every one of them with a fake, so no test ever
// posts a key event, touches the real pasteboard or asks for Accessibility.

/// Which app is frontmost, and who Notch Hub is.
@MainActor
protocol VoiceInsertAppProvider: AnyObject {
  var ownIdentity: VoiceInsertOwnIdentity { get }
  /// `true` while one of Notch Hub's own windows is the key window, so a posted key event would
  /// land in it.
  var isOwnWindowKey: Bool { get }
  /// Reads the frontmost app. It must never activate or focus anything.
  func frontmostApplication() -> VoiceInsertTarget?
}

/// The Accessibility API, for the trust check and for the focused element of one app.
@MainActor
protocol VoiceInsertAccessibility: AnyObject {
  /// Passive check; never prompts.
  func isTrusted() -> Bool
  /// Shows the standard system prompt. Called at most once, after the user pressed Insert.
  func requestTrustPrompt() -> Bool
  /// Reads the focused UI element of `processID` and whether `kAXSelectedTextAttribute` can be set.
  func probeFocusedElement(of processID: Int32) -> VoiceInsertFocusProbe
  /// Sets `kAXSelectedTextAttribute` on the focused element of `processID`.
  func setSelectedText(_ text: String, inFocusedElementOf processID: Int32) -> VoiceInsertAXStatus
  /// The process that owns the system-wide focused UI element, or `nil` when it cannot be read.
  func systemFocusedProcessID() -> Int32?
  /// `true` while Secure Event Input is on (a password field or Secure Keyboard Entry).
  func isSecureEventInputEnabled() -> Bool
}

/// The general pasteboard, reduced to what the paste fallback needs.
@MainActor
protocol VoicePasteboardAccess: AnyObject {
  var changeCount: Int { get }
  /// Reads every item and type. `isComplete` is `false` when something could not be read.
  func snapshot() -> VoicePasteboardSnapshot
  /// Replaces the contents with one text item marked transient and concealed, and returns the
  /// change count after the write, or `nil` when the write failed.
  func writeTransientText(_ text: String) -> Int?
  /// Replaces the contents with `snapshot`. Returns `false` when it could not be written back.
  func restore(_ snapshot: VoicePasteboardSnapshot) -> Bool
}

/// Posts Cmd+V to the system.
@MainActor
protocol VoiceKeystrokePoster: AnyObject {
  func postPasteShortcut() -> Bool
}

/// Opens the Accessibility pane of System Settings.
@MainActor
protocol VoiceInsertSettingsOpener: AnyObject {
  func openAccessibilitySettings()
}

/// Everything the insertion needs from the platform.
@MainActor
struct VoiceInsertServices {
  let apps: any VoiceInsertAppProvider
  let accessibility: any VoiceInsertAccessibility
  let pasteboard: any VoicePasteboardAccess
  let keystrokes: any VoiceKeystrokePoster
  let settings: any VoiceInsertSettingsOpener

  /// Inert services for non-macOS builds and for call sites that never insert. Nothing is trusted,
  /// no app is frontmost and nothing is posted.
  static var unavailable: VoiceInsertServices {
    VoiceInsertServices(
      apps: UnavailableVoiceInsertPlatform(),
      accessibility: UnavailableVoiceInsertPlatform(),
      pasteboard: UnavailableVoiceInsertPlatform(),
      keystrokes: UnavailableVoiceInsertPlatform(),
      settings: UnavailableVoiceInsertPlatform()
    )
  }
}

@MainActor
final class UnavailableVoiceInsertPlatform: VoiceInsertAppProvider, VoiceInsertAccessibility,
  VoicePasteboardAccess, VoiceKeystrokePoster, VoiceInsertSettingsOpener
{
  var ownIdentity: VoiceInsertOwnIdentity {
    VoiceInsertOwnIdentity(
      processID: ProcessInfo.processInfo.processIdentifier, bundleIdentifier: nil)
  }
  var isOwnWindowKey: Bool { false }
  func frontmostApplication() -> VoiceInsertTarget? { nil }
  func isTrusted() -> Bool { false }
  func requestTrustPrompt() -> Bool { false }
  func probeFocusedElement(of processID: Int32) -> VoiceInsertFocusProbe {
    .unavailable(.apiDisabled)
  }
  func setSelectedText(_ text: String, inFocusedElementOf processID: Int32) -> VoiceInsertAXStatus {
    .apiDisabled
  }
  func isSecureEventInputEnabled() -> Bool { false }
  func systemFocusedProcessID() -> Int32? { nil }
  var changeCount: Int { 0 }
  func snapshot() -> VoicePasteboardSnapshot {
    VoicePasteboardSnapshot(items: [], isComplete: true)
  }
  func writeTransientText(_ text: String) -> Int? { nil }
  func restore(_ snapshot: VoicePasteboardSnapshot) -> Bool { false }
  func postPasteShortcut() -> Bool { false }
  func openAccessibilitySettings() {}
}
