import Foundation

/// Supported offline recognition and parsing languages.
public enum VoiceLanguage: String, CaseIterable, Codable, Sendable, Identifiable {
  case auto = "auto"
  case polish = "pl-PL"
  case english = "en-US"

  public var id: Self { self }

  public var title: String {
    switch self {
    case .auto: "Auto (PL / EN)"
    case .polish: "Polski"
    case .english: "English"
    }
  }

  /// Whisper CLI `-l` language argument.
  public var whisperCode: String {
    switch self {
    case .auto: "auto"
    case .polish: "pl"
    case .english: "en"
    }
  }

  /// Concrete locale identifier for Apple Speech (`auto` resolves against preferred languages).
  public func resolvedLocaleIdentifier(preferredLanguages: [String]) -> String {
    switch self {
    case .polish: "pl-PL"
    case .english: "en-US"
    case .auto:
      if preferredLanguages.first?.lowercased().hasPrefix("pl") == true {
        "pl-PL"
      } else {
        "en-US"
      }
    }
  }
}

/// Offline speech-to-text backend selectable in Settings.
public enum VoiceEngineKind: String, CaseIterable, Codable, Sendable, Identifiable {
  case appleSpeech = "appleSpeech"
  case whisperCpp = "whisperCpp"

  public var id: Self { self }

  public var title: String {
    switch self {
    case .appleSpeech: "Apple Speech (On-Device)"
    case .whisperCpp: "whisper.cpp (Local CLI)"
    }
  }
}

/// All seven actions supported by `PluginVoiceCapture`.
public enum VoiceActionKind: String, CaseIterable, Codable, Sendable {
  case reminder
  case calendarEvent
  case task
  case quickNote
  case timer
  case bookmark
  case keepAwake

  public var displayTitle: String {
    switch self {
    case .reminder: "Reminder"
    case .calendarEvent: "Calendar Event"
    case .task: "Task"
    case .quickNote: "Quick Note"
    case .timer: "Timer"
    case .bookmark: "Save Bookmark"
    case .keepAwake: "Keep Awake"
    }
  }

  public var systemImage: String {
    switch self {
    case .reminder: "checklist.unchecked"
    case .calendarEvent: "calendar.badge.plus"
    case .task: "checkmark.circle"
    case .quickNote: "note.text"
    case .timer: "timer"
    case .bookmark: "bookmark"
    case .keepAwake: "cup.and.saucer"
    }
  }
}

public enum VoiceTimerKind: String, CaseIterable, Codable, Sendable {
  case focus
  case pomodoro
}

public enum VoiceKeepAwakeAction: String, CaseIterable, Codable, Sendable {
  case toggle
  case stop
  case fifteenMinutes
  case thirtyMinutes
  case oneHour
  case indefinite

  public var displayLabel: String {
    switch self {
    case .toggle: "Toggle"
    case .stop: "Turn Off"
    case .fifteenMinutes: "15 Minutes"
    case .thirtyMinutes: "30 Minutes"
    case .oneHour: "1 Hour"
    case .indefinite: "Indefinite"
    }
  }
}

public enum VoiceParserSource: String, Codable, Sendable {
  case foundationModels
  case ruleBased
}

/// Validated domain representation of a parsed voice command.
///
/// Confirmation gating is computed strictly from `kind` and can never be overridden by any parser
/// or language model output.
public struct VoiceIntent: Hashable, Codable, Sendable {
  public static let maxTitleLength = 240
  public static let maxNotesLength = 2000

  public let kind: VoiceActionKind
  public let title: String
  public let notes: String?
  public let date: Date?
  public let endDate: Date?
  public let isAllDay: Bool
  public let timerKind: VoiceTimerKind?
  public let timerDurationMinutes: Int?
  public let keepAwakeAction: VoiceKeepAwakeAction?
  public let language: VoiceLanguage
  public let rawTranscript: String
  public let source: VoiceParserSource

  public init(
    kind: VoiceActionKind,
    title: String,
    notes: String? = nil,
    date: Date? = nil,
    endDate: Date? = nil,
    isAllDay: Bool = false,
    timerKind: VoiceTimerKind? = nil,
    timerDurationMinutes: Int? = nil,
    keepAwakeAction: VoiceKeepAwakeAction? = nil,
    language: VoiceLanguage = .english,
    rawTranscript: String = "",
    source: VoiceParserSource = .ruleBased
  ) {
    self.kind = kind
    self.title = title
    self.notes = notes
    self.date = date
    self.endDate = endDate
    self.isAllDay = isAllDay
    self.timerKind = timerKind
    self.timerDurationMinutes = timerDurationMinutes
    self.keepAwakeAction = keepAwakeAction
    self.language = language
    self.rawTranscript = rawTranscript
    self.source = source
  }

  /// Mandatory confirmation gate: ALWAYS `true` for Calendar events, Bookmarks, and Keep Awake.
  public var requiresConfirmation: Bool {
    switch kind {
    case .calendarEvent, .bookmark, .keepAwake: true
    case .reminder, .task, .quickNote, .timer: false
    }
  }
}

/// Persisted user preferences for Voice Capture.
///
/// Every field falls back individually if stored data is missing or corrupted, and
/// `hotkeyEnabled` always defaults to `false` (opt-in).
public struct VoiceCapturePreferences: Hashable, Codable, Sendable {
  public static let timeoutRange: ClosedRange<Int> = 10...120

  public var language: VoiceLanguage
  public var engine: VoiceEngineKind
  public var whisperExecutablePath: String
  public var whisperModelPath: String
  public var useFoundationModels: Bool
  public var hotkeyEnabled: Bool
  public var confirmationTimeoutSeconds: Int

  public init(
    language: VoiceLanguage = .auto,
    engine: VoiceEngineKind = .appleSpeech,
    whisperExecutablePath: String = "",
    whisperModelPath: String = "",
    useFoundationModels: Bool = true,
    hotkeyEnabled: Bool = false,
    confirmationTimeoutSeconds: Int = 30
  ) {
    self.language = language
    self.engine = engine
    self.whisperExecutablePath = whisperExecutablePath
    self.whisperModelPath = whisperModelPath
    self.useFoundationModels = useFoundationModels
    self.hotkeyEnabled = hotkeyEnabled
    self.confirmationTimeoutSeconds = Self.clampTimeout(confirmationTimeoutSeconds)
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = Self()
    let rawLanguage = try? container.decodeIfPresent(String.self, forKey: .language)
    language = rawLanguage.flatMap(VoiceLanguage.init(rawValue:)) ?? defaults.language

    let rawEngine = try? container.decodeIfPresent(String.self, forKey: .engine)
    engine = rawEngine.flatMap(VoiceEngineKind.init(rawValue:)) ?? defaults.engine

    whisperExecutablePath =
      (try? container.decodeIfPresent(String.self, forKey: .whisperExecutablePath))
      ?? defaults.whisperExecutablePath
    whisperModelPath =
      (try? container.decodeIfPresent(String.self, forKey: .whisperModelPath))
      ?? defaults.whisperModelPath
    useFoundationModels =
      (try? container.decodeIfPresent(Bool.self, forKey: .useFoundationModels))
      ?? defaults.useFoundationModels
    // Strictly default to false (opt-in) when missing or invalid.
    hotkeyEnabled =
      (try? container.decodeIfPresent(Bool.self, forKey: .hotkeyEnabled))
      ?? false
    let rawTimeout =
      (try? container.decodeIfPresent(Int.self, forKey: .confirmationTimeoutSeconds))
      ?? defaults.confirmationTimeoutSeconds
    confirmationTimeoutSeconds = Self.clampTimeout(rawTimeout)
  }

  public static func clampTimeout(_ seconds: Int) -> Int {
    min(max(seconds, timeoutRange.lowerBound), timeoutRange.upperBound)
  }
}

/// User-facing failures from `PluginVoiceCapture`. Never embeds raw transcripts or secrets.
public enum VoiceCaptureError: Error, Equatable, Sendable {
  case microphoneDenied
  case speechRecognitionDenied
  case remindersDenied
  case calendarsDenied
  case onDeviceModelUnavailable(locale: String)
  case whisperNotConfigured
  case whisperInvalidPath(String)
  case whisperFailed(code: Int32)
  case whisperTimedOut
  case whisperOutputTooLarge
  case emptyTranscript
  case unrecognizedIntent
  case eventKitFailed(String)
  case pluginUnavailable(String)
  case pluginActionFailed(String)
  case audioEngineFailed(String)
  case hotkeyConflict
  case cancelled

  public var userMessage: String {
    switch self {
    case .microphoneDenied:
      "Microphone permission is denied. Enable it in System Settings."
    case .speechRecognitionDenied:
      "Speech Recognition permission is denied. Enable it in System Settings."
    case .remindersDenied:
      "Reminders permission is denied. Enable it in System Settings."
    case .calendarsDenied:
      "Calendars permission is denied. Enable it in System Settings."
    case .onDeviceModelUnavailable(let locale):
      "On-device speech model for \(locale) is not installed. No audio was sent online."
    case .whisperNotConfigured:
      "Configure both whisper-cli executable and .bin model paths in Settings."
    case .whisperInvalidPath(let reason):
      "Invalid whisper.cpp configuration: \(reason)"
    case .whisperFailed(let code):
      "whisper.cpp exited with status \(code)."
    case .whisperTimedOut:
      "whisper.cpp timed out before finishing transcription."
    case .whisperOutputTooLarge:
      "whisper.cpp produced too much output."
    case .emptyTranscript:
      "No speech was detected."
    case .unrecognizedIntent:
      "Could not match that phrase to a supported action."
    case .eventKitFailed(let message):
      "Could not save item: \(message)"
    case .pluginUnavailable(let name):
      "\(name) plugin is disabled."
    case .pluginActionFailed(let message):
      message
    case .audioEngineFailed(let message):
      "Audio capture failed: \(message)"
    case .hotkeyConflict:
      "Could not register ⌥ Space because another app is using it."
    case .cancelled:
      "Cancelled."
    }
  }
}

/// Injectable clock, calendar, and sleep primitive so tests never depend on wall time.
public struct VoiceTimeSource: Sendable {
  public var now: @Sendable () -> Date
  public var calendar: @Sendable () -> Calendar
  public var sleep: @Sendable (TimeInterval) async throws -> Void

  public init(
    now: @escaping @Sendable () -> Date,
    calendar: @escaping @Sendable () -> Calendar = { Calendar.autoupdatingCurrent },
    sleep: @escaping @Sendable (TimeInterval) async throws -> Void
  ) {
    self.now = now
    self.calendar = calendar
    self.sleep = sleep
  }

  public static let system = Self(
    now: { Date() },
    calendar: { Calendar.autoupdatingCurrent },
    sleep: { try await Task.sleep(for: .seconds($0)) }
  )
}

public enum VoiceTranscriberAvailability: Equatable, Sendable {
  case available
  case modelUnavailable(locale: String)
  case notConfigured
  case invalidConfiguration(String)
}

public enum VoiceCapturePhase: Equatable, Sendable {
  case idle
  case listening(partialTranscript: String)
  case transcribing
  case awaitingConfirmation(VoiceIntent, expiresAt: Date)
  case executing(VoiceIntent)
  case completed(message: String)
  case failed(VoiceCaptureError)
}
