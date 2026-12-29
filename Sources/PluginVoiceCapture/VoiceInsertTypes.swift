import Foundation

// Pure, platform-free decisions for inserting a dictated transcript into the active app
// (`PLG-VOICE-06`). Everything here compiles on Linux and is unit-tested. Accessibility, CGEvent
// and NSPasteboard sit behind the protocols in `VoiceInsertProtocols.swift`.
//
// Privacy: none of these types ever carries the transcript text except `VoicePendingDictation`,
// which keeps it in memory only. Errors, states and activities never embed it.

/// The app that was frontmost when dictation started (or is frontmost now).
struct VoiceInsertTarget: Equatable, Sendable {
  let processID: Int32
  let bundleIdentifier: String?
  let name: String

  /// Two targets are the same app when both the process ID and the bundle identifier match. The
  /// display name is deliberately not part of the identity.
  func isSameApp(as other: VoiceInsertTarget) -> Bool {
    processID == other.processID && bundleIdentifier == other.bundleIdentifier
  }
}

/// Identity of Notch Hub itself, so that nothing is ever inserted into its own windows.
struct VoiceInsertOwnIdentity: Equatable, Sendable {
  let processID: Int32
  let bundleIdentifier: String?

  func matches(_ target: VoiceInsertTarget) -> Bool {
    if target.processID == processID { return true }
    if let own = bundleIdentifier, let other = target.bundleIdentifier, own == other {
      return true
    }
    return false
  }
}

enum VoiceInsertTargetDecision: Equatable, Sendable {
  /// Insert into this app.
  case proceed(VoiceInsertTarget)
  /// The frontmost app differs from the dictation-time app: ask the user first.
  case requiresConfirmation(current: VoiceInsertTarget)
  /// The frontmost app is Notch Hub itself: refuse.
  case refuseOwnApp
  /// There is no frontmost app to insert into.
  case noFrontmostApp
}

enum VoiceInsertTargetPolicy {
  /// Decides whether the current frontmost app may receive the text.
  ///
  /// - `remembered`: frontmost app when dictation started (nil when it was Notch Hub or unknown).
  /// - `confirmed`: an app the user explicitly confirmed after a "Target changed" prompt.
  static func evaluate(
    remembered: VoiceInsertTarget?,
    current: VoiceInsertTarget?,
    own: VoiceInsertOwnIdentity,
    confirmed: VoiceInsertTarget?
  ) -> VoiceInsertTargetDecision {
    guard let current else { return .noFrontmostApp }
    if own.matches(current) { return .refuseOwnApp }
    if let confirmed, confirmed.isSameApp(as: current) { return .proceed(current) }
    if let remembered, !own.matches(remembered), remembered.isSameApp(as: current) {
      return .proceed(current)
    }
    return .requiresConfirmation(current: current)
  }
}

enum VoiceInsertFieldPolicy {
  /// `true` when the role or subrole marks a secure (password) field. Matches the exact
  /// `AXSecureTextField` constant and, defensively, any role or subrole that mentions "secure" or
  /// "password" so a vendor-specific subrole is refused too.
  static func isSecure(role: String?, subrole: String?) -> Bool {
    [role, subrole].contains { value in
      guard let value else { return false }
      if value == "AXSecureTextField" { return true }
      let lowered = value.lowercased()
      return lowered.contains("secure") || lowered.contains("password")
    }
  }
}

/// What Accessibility reported about the focused UI element of the target app.
struct VoiceInsertFocusInfo: Equatable, Sendable {
  let processID: Int32
  let role: String?
  let subrole: String?
  let isSelectedTextSettable: Bool
}

enum VoiceInsertFocusProbe: Equatable, Sendable {
  case element(VoiceInsertFocusInfo)
  case unavailable(VoiceInsertAXStatus)
}

/// `AXError` raw values kept as plain integers so the error mapping compiles everywhere.
enum VoiceInsertAXStatus: Error, Equatable, Sendable {
  case success
  case failure
  case illegalArgument
  case invalidElement
  case cannotComplete
  case attributeUnsupported
  case notImplemented
  case apiDisabled
  case noValue
  case other(Int32)
  /// Not an `AXError`: the adapter refused a secure field right before writing.
  case secureFieldRefused
  /// Not an `AXError`: the focused field could not be verified again right before writing.
  case focusReverifyFailed

  init(rawCode: Int32) {
    switch rawCode {
    case 0: self = .success
    case -25200: self = .failure
    case -25201: self = .illegalArgument
    case -25202: self = .invalidElement
    case -25204: self = .cannotComplete
    case -25205: self = .attributeUnsupported
    case -25208: self = .notImplemented
    case -25211: self = .apiDisabled
    case -25212: self = .noValue
    default: self = .other(rawCode)
    }
  }
}

enum VoiceInsertMethod: Equatable, Sendable {
  case accessibility
  case pasteboard

  var title: String {
    switch self {
    case .accessibility: L10n.string("Accessibility")
    case .pasteboard: L10n.string("clipboard paste")
    }
  }
}

/// User-facing failures of the insertion. Never embeds the transcript.
enum VoiceInsertError: Error, Equatable, Sendable {
  case accessibilityNeedsPrompt
  case accessibilityNotGranted
  case accessibilityPromptShown
  case noFrontmostApp
  case ownApplication
  case secureField
  case secureInputActive
  case noFocusedField
  case focusUnreadable
  case fieldNotWritable
  case accessibilityFailed
  case targetUnavailable
  case clipboardNotRestorable
  case clipboardWriteFailed
  case keystrokeFailed
  case nothingToInsert

  var userMessage: String {
    switch self {
    case .accessibilityNeedsPrompt:
      L10n.string("Press Insert to grant the Accessibility access this needs.")
    case .accessibilityNotGranted:
      L10n.string(
        "Allow Notch Hub in System Settings › Privacy & Security › Accessibility, then press Insert again."
      )
    case .accessibilityPromptShown:
      L10n.string("Grant Accessibility access in the system prompt, then press Insert again.")
    case .noFrontmostApp:
      L10n.string("No app to insert into. Click into a text field of another app first.")
    case .ownApplication:
      L10n.string("Notch Hub never inserts text into its own windows. Switch to the target app.")
    case .secureField:
      L10n.string("That is a password field. Nothing was inserted.")
    case .secureInputActive:
      L10n.string(
        "Secure input is active (a password field or Secure Keyboard Entry). Nothing was inserted."
      )
    case .noFocusedField:
      L10n.string(
        "No text field is focused in the target app. Enable the clipboard paste fallback in Settings to paste anyway."
      )
    case .focusUnreadable:
      L10n.string(
        "Could not check what is focused in the target app, so nothing was inserted. Try again.")
    case .fieldNotWritable:
      L10n.string(
        "The focused field does not accept inserted text. Enable the clipboard paste fallback in Settings to paste instead."
      )
    case .accessibilityFailed:
      L10n.string(
        "The target app did not accept the text. Enable the clipboard paste fallback in Settings to paste instead."
      )
    case .targetUnavailable:
      L10n.string("The target app is no longer available.")
    case .clipboardNotRestorable:
      L10n.string(
        "Your clipboard holds data that cannot be saved and restored safely, so nothing was pasted."
      )
    case .clipboardWriteFailed:
      L10n.string("Could not use the clipboard. Nothing was pasted.")
    case .keystrokeFailed:
      L10n.string("Could not send the paste shortcut. Your clipboard was left unchanged.")
    case .nothingToInsert:
      L10n.string("There is no dictation to insert.")
    }
  }

  /// `true` when the user can fix it in System Settings, so the UI offers a deep link.
  var offersAccessibilitySettings: Bool {
    switch self {
    case .accessibilityNotGranted, .accessibilityPromptShown: true
    default: false
    }
  }
}

enum VoiceInsertErrorMapper {
  /// Maps an `AXError` raised while writing `kAXSelectedTextAttribute` to a user-facing error.
  static func error(forWrite status: VoiceInsertAXStatus) -> VoiceInsertError {
    switch status {
    case .success: .accessibilityFailed
    case .apiDisabled: .accessibilityNotGranted
    case .invalidElement: .targetUnavailable
    case .secureFieldRefused: .secureField
    case .focusReverifyFailed: .focusUnreadable
    case .attributeUnsupported, .noValue, .notImplemented: .fieldNotWritable
    case .failure, .illegalArgument, .cannotComplete, .other: .accessibilityFailed
    }
  }

  /// Maps an `AXError` raised while reading the focused element.
  ///
  /// Only "there is genuinely no focused element" (`noValue`, `attributeUnsupported`,
  /// `notImplemented`) is `.noFocusedField`. A timeout or any other failure means the field could
  /// not be inspected, which is `.focusUnreadable` and never falls back to the clipboard.
  static func error(forFocusRead status: VoiceInsertAXStatus) -> VoiceInsertError {
    switch status {
    case .apiDisabled: .accessibilityNotGranted
    case .invalidElement: .targetUnavailable
    case .secureFieldRefused: .secureField
    case .focusReverifyFailed: .focusUnreadable
    case .noValue, .attributeUnsupported, .notImplemented: .noFocusedField
    case .success, .failure, .illegalArgument, .cannotComplete, .other: .focusUnreadable
    }
  }

  /// Only failures of the Accessibility *route* may fall back to the clipboard. A missing
  /// permission, a secure field, a target that vanished or a foreign target never do.
  static func allowsPasteFallback(after error: VoiceInsertError) -> Bool {
    switch error {
    case .noFocusedField, .fieldNotWritable, .accessibilityFailed: true
    case .accessibilityNeedsPrompt, .accessibilityNotGranted, .accessibilityPromptShown,
      .focusUnreadable, .noFrontmostApp, .ownApplication,
      .secureField, .secureInputActive, .targetUnavailable, .clipboardNotRestorable,
      .clipboardWriteFailed, .keystrokeFailed, .nothingToInsert:
      false
    }
  }
}

// MARK: - Route planning

/// What to do with the focused element once the target is settled.
enum VoiceInsertRoute: Equatable, Sendable {
  case accessibility
  case pasteboard
  case refuse(VoiceInsertError)
}

enum VoiceInsertRoutePolicy {
  /// Plans the route from the focus probe and the settings.
  ///
  /// The secure-field rule and the foreign-element rule apply to both routes and are checked
  /// first: a secure field is never written to, and never pasted into.
  static func plan(
    probe: VoiceInsertFocusProbe,
    target: VoiceInsertTarget,
    isSecureInputActive: Bool,
    allowPasteFallback: Bool
  ) -> VoiceInsertRoute {
    if isSecureInputActive { return .refuse(.secureInputActive) }

    switch probe {
    case .element(let info):
      if info.processID != target.processID { return .refuse(.targetUnavailable) }
      // An element whose role could not be read was never verified as not being a password field.
      guard info.role != nil else { return .refuse(.focusUnreadable) }
      if VoiceInsertFieldPolicy.isSecure(role: info.role, subrole: info.subrole) {
        return .refuse(.secureField)
      }
      if info.isSelectedTextSettable { return .accessibility }
      return allowPasteFallback ? .pasteboard : .refuse(.fieldNotWritable)
    case .unavailable(let status):
      let error = VoiceInsertErrorMapper.error(forFocusRead: status)
      if VoiceInsertErrorMapper.allowsPasteFallback(after: error), allowPasteFallback {
        return .pasteboard
      }
      return .refuse(error)
    }
  }
}

// MARK: - Pasteboard snapshot and restore decision

/// A byte-exact copy of everything on the general pasteboard: every item, every type.
struct VoicePasteboardSnapshot: Equatable, Sendable {
  struct Entry: Equatable, Sendable {
    let type: String
    let data: Data
  }

  struct Item: Equatable, Sendable {
    let entries: [Entry]
  }

  let items: [Item]
  /// `false` when a declared type could not be read, so a restore would lose data.
  let isComplete: Bool

  var totalBytes: Int {
    items.reduce(0) { $0 + $1.entries.reduce(0) { $0 + $1.data.count } }
  }

  var isEmpty: Bool { items.isEmpty }
}

enum VoicePasteboardPolicy {
  /// Upper bound of what is copied into memory to be restored afterwards.
  static let maxSnapshotBytes = 32 * 1024 * 1024

  /// How long the transcript stays on the pasteboard before the original contents come back. Long
  /// enough for a slow target app to read it on Cmd+V.
  static let restoreDelay: TimeInterval = 1.0

  /// Types that tell clipboard managers to skip an item.
  static let transientType = "org.nspasteboard.TransientType"
  static let concealedType = "org.nspasteboard.ConcealedType"

  /// The marker types added next to the plain text of the transient item.
  static let concealmentTypes = [transientType, concealedType]

  /// A snapshot is only usable when restoring it cannot lose the user's data.
  static func canRestore(_ snapshot: VoicePasteboardSnapshot) -> Bool {
    snapshot.isComplete && snapshot.totalBytes <= maxSnapshotBytes
  }

  enum RestoreDecision: Equatable, Sendable {
    case restore
    case leaveAlone
  }

  /// Restore only if nobody wrote to the pasteboard since the transcript was put there.
  static func restoreDecision(expectedChangeCount: Int, currentChangeCount: Int) -> RestoreDecision
  {
    expectedChangeCount == currentChangeCount ? .restore : .leaveAlone
  }
}

// MARK: - State machine

enum VoiceInsertState: Equatable, Sendable {
  case idle
  /// The frontmost app is not the one dictation started in. Waits for an explicit confirmation.
  case needsConfirmation(current: VoiceInsertTarget)
  case requestingPermission
  case inserting
  case inserted(VoiceInsertMethod)
  case failed(VoiceInsertError)

  var isBusy: Bool {
    switch self {
    case .requestingPermission, .inserting: true
    case .idle, .needsConfirmation, .inserted, .failed: false
    }
  }
}

/// A dictation waiting to be inserted. Lives in memory only; never persisted, never logged.
struct VoicePendingDictation: Equatable, Sendable {
  let text: String
  let target: VoiceInsertTarget?
}

// MARK: - Preferences

/// Persisted settings of the insertion feature. Both switches are opt-in.
struct VoiceInsertPreferences: Equatable, Codable, Sendable {
  var insertAutomaticallyAfterDictation: Bool
  var allowClipboardPasteFallback: Bool

  init(
    insertAutomaticallyAfterDictation: Bool = false,
    allowClipboardPasteFallback: Bool = false
  ) {
    self.insertAutomaticallyAfterDictation = insertAutomaticallyAfterDictation
    self.allowClipboardPasteFallback = allowClipboardPasteFallback
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    insertAutomaticallyAfterDictation =
      (try? container.decodeIfPresent(Bool.self, forKey: .insertAutomaticallyAfterDictation))
      ?? false
    allowClipboardPasteFallback =
      (try? container.decodeIfPresent(Bool.self, forKey: .allowClipboardPasteFallback)) ?? false
  }
}
