import Foundation

/// Normalizes text for case-, diacritic-, and Polish `ł`-insensitive matching.
enum VoiceTextSanitizer {
  /// Strips ASCII control characters (except whitespace normalized to single spaces) and Unicode
  /// bidi override characters, collapses whitespace, and caps output length.
  static func cleanField(_ text: String, maxLength: Int) -> String {
    var scalars: [Unicode.Scalar] = []
    scalars.reserveCapacity(min(text.count, maxLength))
    var lastWasSpace = true

    for scalar in text.unicodeScalars {
      if isBidiOrUnsafeControl(scalar) {
        continue
      }
      if scalar == "\n" || scalar == "\r" || scalar == "\t" || scalar == " "
        || scalar.properties.isWhitespace
      {
        if !lastWasSpace {
          scalars.append(" ")
          lastWasSpace = true
        }
        continue
      }
      scalars.append(scalar)
      lastWasSpace = false
      if scalars.count >= maxLength {
        break
      }
    }

    var result = String(String.UnicodeScalarView(scalars))
    while result.last == " " {
      result.removeLast()
    }
    return result
  }

  /// Lowercases, strips diacritics, and folds Polish `ł`/`Ł` to `l` (matching `CommandPaletteRegistry`).
  static func foldForMatching(_ text: String) -> String {
    text
      .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
      .replacingOccurrences(of: "ł", with: "l")
  }

  private static func isBidiOrUnsafeControl(_ scalar: Unicode.Scalar) -> Bool {
    let v = scalar.value
    if v < 0x20 && v != 0x09 && v != 0x0A && v != 0x0D { return true }
    if v == 0x7F || (0x80...0x9F).contains(v) { return true }
    // Unicode bidi overrides / isolates / marks (spoofing protection)
    if v == 0x061C || v == 0x200E || v == 0x200F || (0x202A...0x202E).contains(v)
      || (0x2066...0x2069).contains(v)
    {
      return true
    }
    return false
  }
}

/// Validates untrusted JSON output from a language model before constructing a `VoiceIntent`.
enum VoiceIntentDTOValidator {
  static let maxRawJSONBytes = 16 * 1024
  static let maxYearOffset = 10
  /// Kept in sync with `TimersConfiguration.minutesRange` in `PluginTimers`.
  static let timerMinutesRange = 1...180

  enum ValidationError: Error, Equatable {
    case payloadTooLarge
    case invalidJSON
    case unknownAction
    case emptyTitle
    case invalidDate
    case dateOutOfRange
    case unexpectedKey(String)
  }

  private static let allowedKeys: Set<String> = [
    "action", "title", "notes", "date", "endDate", "isAllDay", "timerKind", "timerDurationMinutes",
    "keepAwakeAction",
  ]

  private struct RawDTO: Decodable {
    let action: String
    let title: String
    let notes: String?
    let date: String?
    let endDate: String?
    let isAllDay: Bool?
    let timerKind: String?
    let timerDurationMinutes: Int?
    let keepAwakeAction: String?
  }

  /// Returns `nil` for non-timer intents, Pomodoro timers, or non-positive durations; otherwise
  /// clamps to `timerMinutesRange`.
  static func normalizedTimerDurationMinutes(
    _ minutes: Int?,
    kind: VoiceActionKind,
    timerKind: VoiceTimerKind?
  ) -> Int? {
    guard kind == .timer, timerKind != .pomodoro, let minutes, minutes > 0 else {
      return nil
    }
    return min(max(minutes, timerMinutesRange.lowerBound), timerMinutesRange.upperBound)
  }

  /// Extracts a JSON object from `response`, rejects any unknown key (including tampered
  /// `requiresConfirmation`), sanitizes all strings, and validates timezone-aware ISO-8601 dates
  /// within `±10` years of `now`.
  static func decodeAndValidate(
    _ response: String,
    language: VoiceLanguage,
    rawTranscript: String,
    now: Date,
    calendar: Calendar
  ) throws -> VoiceIntent {
    guard response.utf8.count <= maxRawJSONBytes else {
      throw ValidationError.payloadTooLarge
    }
    let jsonText = extractJSONObject(from: response)
    guard let data = jsonText.data(using: .utf8),
      let rawObject = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else {
      throw ValidationError.invalidJSON
    }
    for key in rawObject.keys where !allowedKeys.contains(key) {
      throw ValidationError.unexpectedKey(key)
    }

    guard let dto = try? JSONDecoder().decode(RawDTO.self, from: data) else {
      throw ValidationError.invalidJSON
    }
    guard let kind = parseActionKind(dto.action) else {
      throw ValidationError.unknownAction
    }

    let cleanTitle = VoiceTextSanitizer.cleanField(dto.title, maxLength: VoiceIntent.maxTitleLength)
    guard !cleanTitle.isEmpty || kind == .bookmark || kind == .keepAwake || kind == .timer else {
      throw ValidationError.emptyTitle
    }

    let cleanNotes = dto.notes.map {
      VoiceTextSanitizer.cleanField($0, maxLength: VoiceIntent.maxNotesLength)
    }.flatMap { $0.isEmpty ? nil : $0 }

    let allowsDates: Bool =
      switch kind {
      case .reminder, .calendarEvent, .task: true
      case .timer, .keepAwake, .bookmark, .quickNote: false
      }

    let parsedDate: Date?
    let parsedEndDate: Date?
    if allowsDates {
      parsedDate = try dto.date.flatMap { text -> Date? in
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return try parseStrictISO8601(trimmed, now: now, calendar: calendar)
      }
      parsedEndDate = try dto.endDate.flatMap { text -> Date? in
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return try parseStrictISO8601(trimmed, now: now, calendar: calendar)
      }
    } else {
      parsedDate = nil
      parsedEndDate = nil
    }

    let resolvedEndDate: Date? =
      if let start = parsedDate, let end = parsedEndDate, end > start {
        end
      } else if kind == .calendarEvent, let start = parsedDate {
        calendar.date(byAdding: .minute, value: 30, to: start)
      } else {
        nil
      }

    let resolvedTimerKind =
      kind == .timer
      ? (dto.timerKind.flatMap { VoiceTimerKind(rawValue: $0.lowercased()) } ?? .focus) : nil
    let resolvedTimerDurationMinutes = Self.normalizedTimerDurationMinutes(
      dto.timerDurationMinutes,
      kind: kind,
      timerKind: resolvedTimerKind
    )
    let resolvedKeepAwakeAction =
      kind == .keepAwake ? (dto.keepAwakeAction.flatMap(parseKeepAwakeAction) ?? .toggle) : nil

    let effectiveTitle: String
    switch kind {
    case .keepAwake:
      let action = resolvedKeepAwakeAction ?? .toggle
      effectiveTitle =
        action == .stop
        ? "Turn off Keep Awake"
        : (action == .toggle ? "Toggle Keep Awake" : "Keep Awake (\(action.displayLabel))")
    case .timer:
      let genericTimerTitles: Set<String> = [
        "pomodoro", "timer", "focus", "focus timer",
        "start pomodoro", "start focus", "start focus timer",
        "minutnik", "minutnik skupienia",
      ]
      if cleanTitle.isEmpty || genericTimerTitles.contains(cleanTitle.lowercased()) {
        switch (resolvedTimerKind ?? .focus, language) {
        case (.pomodoro, .polish): effectiveTitle = "Uruchom Pomodoro"
        case (.pomodoro, _): effectiveTitle = "Start Pomodoro"
        case (.focus, .polish): effectiveTitle = "Uruchom minutnik skupienia"
        case (.focus, _): effectiveTitle = "Start Focus Timer"
        }
      } else {
        effectiveTitle = cleanTitle
      }
    case .bookmark:
      effectiveTitle = cleanTitle.isEmpty ? "Save current tab" : cleanTitle
    default:
      effectiveTitle = cleanTitle
    }

    return VoiceIntent(
      kind: kind,
      title: effectiveTitle,
      notes: cleanNotes,
      date: parsedDate,
      endDate: resolvedEndDate,
      isAllDay: dto.isAllDay ?? false,
      timerKind: resolvedTimerKind,
      timerDurationMinutes: resolvedTimerDurationMinutes,
      keepAwakeAction: resolvedKeepAwakeAction,
      language: language,
      rawTranscript: VoiceTextSanitizer.cleanField(
        rawTranscript, maxLength: VoiceIntent.maxNotesLength),
      source: .foundationModels
    )
  }

  private static func extractJSONObject(from text: String) -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let start = trimmed.firstIndex(of: "{"),
      let end = trimmed.lastIndex(of: "}"),
      start <= end
    else {
      return trimmed
    }
    return String(trimmed[start...end])
  }

  private static func parseActionKind(_ raw: String) -> VoiceActionKind? {
    switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "reminder": return .reminder
    case "calendarevent", "calendar_event", "calendar": return .calendarEvent
    case "task": return .task
    case "quicknote", "quick_note", "note": return .quickNote
    case "timer": return .timer
    case "bookmark": return .bookmark
    case "keepawake", "keep_awake": return .keepAwake
    default: return nil
    }
  }

  private static func parseKeepAwakeAction(_ raw: String) -> VoiceKeepAwakeAction? {
    switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "toggle": return .toggle
    case "stop", "off": return .stop
    case "fifteenminutes", "fifteen_minutes", "15m": return .fifteenMinutes
    case "thirtyminutes", "thirty_minutes", "30m": return .thirtyMinutes
    case "onehour", "one_hour", "1h": return .oneHour
    case "indefinite", "forever": return .indefinite
    default: return nil
    }
  }

  /// Requires explicit timezone designator (`Z` or `±HH:MM`) and rejects dates outside ±10 years.
  private static func parseStrictISO8601(
    _ text: String,
    now: Date,
    calendar: Calendar
  ) throws -> Date {
    let hasExplicitTZ =
      text.hasSuffix("Z") || text.hasSuffix("z")
      || text.range(of: #"[+-]\d{2}:\d{2}$"#, options: .regularExpression) != nil
    guard hasExplicitTZ else {
      throw ValidationError.invalidDate
    }
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let parsed: Date?
    if let withFrac = formatter.date(from: text) {
      parsed = withFrac
    } else {
      formatter.formatOptions = [.withInternetDateTime]
      parsed = formatter.date(from: text)
    }
    guard let date = parsed else {
      throw ValidationError.invalidDate
    }
    guard
      let earliest = calendar.date(byAdding: .year, value: -maxYearOffset, to: now),
      let latest = calendar.date(byAdding: .year, value: maxYearOffset, to: now),
      date >= earliest,
      date <= latest
    else {
      throw ValidationError.dateOutOfRange
    }
    return date
  }
}
