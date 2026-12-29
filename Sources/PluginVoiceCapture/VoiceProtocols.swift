import Foundation

/// Outcome of routing an action to a sibling Notch Hub plugin via `NotchHubApp`.
public enum VoiceDispatchResult: Equatable, Sendable {
  case performed
  case unavailable(pluginName: String)
  case failed(String)
}

/// Closure bridge injected from `BuiltInPlugins.swift` so `PluginVoiceCapture` never imports
/// another plugin module or `NotchCore`.
public struct VoicePluginDispatcher: Sendable {
  public var addTask:
    @MainActor @Sendable (_ title: String, _ scheduledOn: Date?) -> VoiceDispatchResult
  public var addNote: @MainActor @Sendable (_ text: String) -> VoiceDispatchResult
  public var startTimer:
    @MainActor @Sendable (_ kind: VoiceTimerKind, _ durationMinutes: Int?) -> VoiceDispatchResult
  public var saveBookmark: @MainActor @Sendable () -> VoiceDispatchResult
  public var keepAwake: @MainActor @Sendable (_ action: VoiceKeepAwakeAction) -> VoiceDispatchResult

  public init(
    addTask: @escaping @MainActor @Sendable (String, Date?) -> VoiceDispatchResult,
    addNote: @escaping @MainActor @Sendable (String) -> VoiceDispatchResult,
    startTimer: @escaping @MainActor @Sendable (VoiceTimerKind, Int?) -> VoiceDispatchResult,
    saveBookmark: @escaping @MainActor @Sendable () -> VoiceDispatchResult,
    keepAwake: @escaping @MainActor @Sendable (VoiceKeepAwakeAction) -> VoiceDispatchResult
  ) {
    self.addTask = addTask
    self.addNote = addNote
    self.startTimer = startTimer
    self.saveBookmark = saveBookmark
    self.keepAwake = keepAwake
  }

  /// No-op dispatcher used when sibling plugins are not wired (e.g. standalone tests).
  public static let unavailable = Self(
    addTask: { _, _ in .unavailable(pluginName: "Tasks & Planner") },
    addNote: { _ in .unavailable(pluginName: "Tasks & Planner") },
    startTimer: { _, _ in .unavailable(pluginName: "Timers") },
    saveBookmark: { .unavailable(pluginName: "Bookmarks") },
    keepAwake: { _ in .unavailable(pluginName: "Keep Awake") }
  )
}

/// Pluggable offline speech-to-text backend.
public protocol VoiceTranscriber: Sendable {
  /// Checks offline readiness before any microphone permission prompt is shown.
  func availability(for preferences: VoiceCapturePreferences) -> VoiceTranscriberAvailability

  /// Captures speech and returns the final transcript.
  ///
  /// Only invoked after the model has obtained required permissions through `context.requestAccess`.
  func transcribe(
    preferences: VoiceCapturePreferences,
    onPartial: @escaping @MainActor @Sendable (String) -> Void,
    onTranscribing: @escaping @MainActor @Sendable () -> Void
  ) async throws -> String

  /// Signals the active recording session to stop listening and finalize transcription if possible.
  @MainActor func finishRecording()

  /// Synchronously tears down audio engines, subprocesses, and temporary audio files.
  @MainActor func stop()
}

/// Lazily invoked system permission prompts passed inside `context.requestAccess`.
public protocol VoicePermissionBridge: Sendable {
  func requestMicrophone() async -> Bool
  func requestSpeechRecognition() async -> Bool
  func requestReminders() async -> Bool
  func requestCalendars() async -> Bool
}

/// Pluggable local intent parser (Foundation Models or deterministic rule-based).
public protocol VoiceIntentParser: Sendable {
  func parse(
    _ transcript: String,
    language: VoiceLanguage,
    useFoundationModels: Bool,
    now: Date,
    calendar: Calendar
  ) async throws -> VoiceIntent
}

/// Native EventKit bridge for saving Reminders and Calendar events.
public protocol VoiceEventKitStore: Sendable {
  func createReminder(title: String, notes: String?, dueDate: Date?) async throws
  func createCalendarEvent(
    title: String,
    notes: String?,
    startDate: Date,
    endDate: Date,
    isAllDay: Bool
  ) async throws
}

/// Global shortcut registrar (`⌥ Space`).
@MainActor
public protocol VoiceHotkeyRegistrar: AnyObject {
  /// Returns `false` when the shortcut cannot be registered (e.g. conflict with another app).
  func register(onTrigger: @escaping @MainActor @Sendable () -> Void) -> Bool

  /// Synchronously unregisters the shortcut and releases its handler.
  func unregister()
}

/// Default no-op hotkey registrar for non-macOS compilation and standalone tests.
@MainActor
final class UnavailableVoiceHotkeyRegistrar: VoiceHotkeyRegistrar {
  func register(onTrigger: @escaping @MainActor @Sendable () -> Void) -> Bool { false }
  func unregister() {}
}
