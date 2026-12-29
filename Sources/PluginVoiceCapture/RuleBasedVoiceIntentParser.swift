import Foundation

/// Deterministic pure Swift intent parser supporting Polish and English across all 7 actions.
///
/// Serves both as the standalone parser on 8 GB M1 Macs and as the guaranteed fallback whenever
/// Apple Foundation Models are unavailable, disabled, or produce invalid output.
public struct RuleBasedVoiceIntentParser: VoiceIntentParser, Sendable {
  public init() {}

  public func parse(
    _ transcript: String,
    language: VoiceLanguage,
    useFoundationModels: Bool = false,
    now: Date,
    calendar: Calendar
  ) async throws -> VoiceIntent {
    try parseSync(transcript, language: language, now: now, calendar: calendar)
  }

  public func parseSync(
    _ transcript: String,
    language: VoiceLanguage,
    now: Date,
    calendar: Calendar
  ) throws -> VoiceIntent {
    let cleaned = VoiceTextSanitizer.cleanField(transcript, maxLength: VoiceIntent.maxNotesLength)
    guard !cleaned.isEmpty else {
      throw VoiceCaptureError.emptyTranscript
    }

    let resolvedLanguage = Self.detectLanguage(cleaned, preferred: language)
    let folded = VoiceTextSanitizer.foldForMatching(cleaned)

    if let intent = Self.matchKeepAwake(
      cleaned: cleaned, folded: folded, language: resolvedLanguage)
    {
      return intent
    }
    if let intent = Self.matchBookmark(cleaned: cleaned, folded: folded, language: resolvedLanguage)
    {
      return intent
    }
    if let intent = Self.matchTimer(cleaned: cleaned, folded: folded, language: resolvedLanguage) {
      return intent
    }
    if let intent = Self.matchCalendarEvent(
      cleaned: cleaned, folded: folded, language: resolvedLanguage, now: now, calendar: calendar)
    {
      return intent
    }
    if let intent = Self.matchReminder(
      cleaned: cleaned, folded: folded, language: resolvedLanguage, now: now, calendar: calendar)
    {
      return intent
    }
    if let intent = Self.matchTask(
      cleaned: cleaned, folded: folded, language: resolvedLanguage, now: now, calendar: calendar)
    {
      return intent
    }
    if let intent = Self.matchQuickNote(
      cleaned: cleaned, folded: folded, language: resolvedLanguage)
    {
      return intent
    }

    throw VoiceCaptureError.unrecognizedIntent
  }

  // MARK: Language detection

  static func detectLanguage(_ text: String, preferred: VoiceLanguage) -> VoiceLanguage {
    if preferred != .auto { return preferred }
    let polishDiacritics = CharacterSet(charactersIn: "ąćęłńóśźżĄĆĘŁŃÓŚŹŻ")
    if text.unicodeScalars.contains(where: { polishDiacritics.contains($0) }) {
      return .polish
    }
    let folded = VoiceTextSanitizer.foldForMatching(text)
    let polishMarkers: Set<String> = [
      "przypomnij", "przypomnienie", "zadanie", "notatka", "notatke", "zanotuj",
      "zakladka", "zakladke", "zapisz", "spotkanie", "wydarzenie", "kalendarz",
      "kalendarza", "dzisiaj", "dzis", "jutro", "pojutrze", "minutnik", "skupienia",
      "nie", "usypiaj", "ekranu", "aktywnosc", "godzine", "wlacz", "wylacz", "umow",
    ]
    let words = folded.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    if words.contains(where: { polishMarkers.contains($0) }) {
      return .polish
    }
    return .english
  }

  // MARK: Action matchers

  private static func matchKeepAwake(
    cleaned: String,
    folded: String,
    language: VoiceLanguage
  ) -> VoiceIntent? {
    let triggers = [
      "nie usypiaj",
      "nie wylaczaj ekranu",
      "utrzymuj aktywnosc",
      "wlacz keep awake",
      "wylacz keep awake",
      "keep awake",
      "stay awake",
      "prevent sleep",
      "caffeinate",
      "disable keep awake",
      "turn off keep awake",
      "stop keep awake",
    ]
    guard triggers.contains(where: { folded.contains($0) }) else { return nil }

    let isNegatedPolishKeepOn =
      folded.contains("nie wylaczaj") || folded.contains("nie usypiaj")
    let tokens = folded.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    let hasStandaloneWylacz = tokens.enumerated().contains { index, token in
      token == "wylacz" && (index == 0 || tokens[index - 1] != "nie")
    }
    let isExplicitStop =
      !isNegatedPolishKeepOn
      && (folded.contains("wylacz keep awake")
        || folded.contains("disable keep awake")
        || folded.contains("turn off keep awake")
        || folded.contains("stop keep awake")
        || folded.contains("keep awake off")
        || folded.contains("stop")
        || folded.contains("turn off")
        || folded.contains("disable")
        || folded.hasSuffix(" off")
        || hasStandaloneWylacz)

    let action: VoiceKeepAwakeAction
    if isExplicitStop {
      action = .stop
    } else if folded.contains("15m") || folded.contains("15 min") || folded.contains("fifteen")
      || folded.contains("pietnascie")
    {
      action = .fifteenMinutes
    } else if folded.contains("30m") || folded.contains("30 min") || folded.contains("thirty")
      || folded.contains("trzydziesci") || folded.contains("pol godziny")
      || folded.contains("half an hour")
    {
      action = .thirtyMinutes
    } else if folded.contains("1h") || folded.contains("1 hour") || folded.contains("an hour")
      || folded.contains("one hour") || folded.contains("godzine") || folded.contains("1 godz")
    {
      action = .oneHour
    } else if folded.contains("indefinite") || folded.contains("forever")
      || folded.contains("bez limitu") || folded.contains("na stale")
    {
      action = .indefinite
    } else {
      action = .toggle
    }

    let title =
      action == .stop
      ? "Turn off Keep Awake"
      : (action == .toggle ? "Toggle Keep Awake" : "Keep Awake (\(action.displayLabel))")

    return VoiceIntent(
      kind: .keepAwake,
      title: title,
      keepAwakeAction: action,
      language: language,
      rawTranscript: cleaned,
      source: .ruleBased
    )
  }

  private static func matchBookmark(
    cleaned: String,
    folded: String,
    language: VoiceLanguage
  ) -> VoiceIntent? {
    let prefixes = [
      "zapisz zakladke", "dodaj zakladke", "zapisz strone", "zapisz karte", "zakladka",
      "save bookmark", "save current tab", "save this tab", "save tab", "save page",
      "bookmark this", "bookmark tab", "bookmark page", "bookmark",
    ]
    guard matchPrefix(folded, candidates: prefixes) != nil else { return nil }
    return VoiceIntent(
      kind: .bookmark,
      title: language == .polish ? "Zapisz aktywną kartę" : "Save current tab",
      language: language,
      rawTranscript: cleaned,
      source: .ruleBased
    )
  }

  private static func matchTimer(
    cleaned: String,
    folded: String,
    language: VoiceLanguage
  ) -> VoiceIntent? {
    let isPomodoro = folded.contains("pomodoro")
    let parsedDuration = isPomodoro ? nil : extractTimerDurationMinutes(from: folded)
    let isSetDurationTimer =
      folded.range(of: #"\bset\s+(?:a\s+)?.+\s+timer\b"#, options: .regularExpression) != nil
    let hasTimerDurationSuffix = folded.hasSuffix(" timer") && parsedDuration != nil
    let isTimer =
      isPomodoro
      || folded.contains("focus timer")
      || folded.contains("start focus")
      || folded.contains("tryb skupienia")
      || folded.contains("wlacz fokus")
      || folded.contains("minutnik")
      || folded.contains("odliczanie")
      || folded.contains("start timer")
      || folded.contains("wlacz timer")
      || folded.contains("ustaw timer")
      || folded.hasPrefix("timer")
      || folded.contains("set a timer")
      || folded.contains("set timer")
      || isSetDurationTimer
      || hasTimerDurationSuffix

    guard isTimer else { return nil }

    let kind: VoiceTimerKind = isPomodoro ? .pomodoro : .focus
    let durationMinutes = VoiceIntentDTOValidator.normalizedTimerDurationMinutes(
      parsedDuration,
      kind: .timer,
      timerKind: kind
    )
    let title: String
    switch (kind, language) {
    case (.pomodoro, .polish): title = "Uruchom Pomodoro"
    case (.pomodoro, _): title = "Start Pomodoro"
    case (.focus, .polish): title = "Uruchom minutnik skupienia"
    case (.focus, _): title = "Start Focus Timer"
    }

    return VoiceIntent(
      kind: .timer,
      title: title,
      timerKind: kind,
      timerDurationMinutes: durationMinutes,
      language: language,
      rawTranscript: cleaned,
      source: .ruleBased
    )
  }

  private static func extractTimerDurationMinutes(from folded: String) -> Int? {
    // 1. Combined hours + minutes (e.g. "1h 30m", "1 hour and 15 minutes", "1 godzina 30 minut").
    if let groups = firstMatchGroups(
      in: folded,
      pattern:
        #"(\d+(?:[.,]\d+)?)\s*(?:godzin[aye]?|godz\.?|hours?|hrs?|h)\s*(?:(?:i|and)\s+)?(\d+)\s*(?:minut(?:es?|y|a|e)?|mins?|m)\b"#
    ),
      groups.count == 2,
      let hours = Double(groups[0].replacingOccurrences(of: ",", with: ".")),
      let minutes = Int(groups[1])
    {
      let total = Int((hours * 60).rounded()) + minutes
      return total > 0 ? total : nil
    }

    // 2. Word-form fractions and single hour.
    if folded.range(
      of: #"\b(?:pol\s+godzin[aye]?|half\s+(?:an\s+)?hour)\b"#,
      options: .regularExpression
    ) != nil {
      return 30
    }
    if folded.range(
      of: #"\b(?:kwadrans|quarter\s+(?:of\s+an\s+)?hour)\b"#,
      options: .regularExpression
    ) != nil {
      return 15
    }

    // 3. Fractional or integer hours (e.g. "1,5 godziny", "1.5 hours", "1 godzina", "2h").
    if let groups = firstMatchGroups(
      in: folded,
      pattern: #"(\d+(?:[.,]\d+)?)\s*(?:godzin[aye]?|godz\.?|hours?|hrs?|h)\b"#
    ),
      groups.count == 1,
      let hours = Double(groups[0].replacingOccurrences(of: ",", with: "."))
    {
      let total = Int((hours * 60).rounded())
      return total > 0 ? total : nil
    }

    if folded.range(
      of: #"\b(?:an|one|jedna)\s+(?:hour|godzin[aye]?)\b"#,
      options: .regularExpression
    ) != nil {
      return 60
    }

    // 4. Minutes (e.g. "15 minut", "10 min", "45 minute", "20 minutes").
    if let groups = firstMatchGroups(
      in: folded,
      pattern: #"(\d+)\s*(?:minut(?:es?|y|a|e)?|mins?|m)\b"#
    ),
      groups.count == 1,
      let minutes = Int(groups[0])
    {
      return minutes > 0 ? minutes : nil
    }

    return nil
  }

  private static func firstMatchGroups(in text: String, pattern: String) -> [String]? {
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
    let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
    guard let match = regex.firstMatch(in: text, range: fullRange) else { return nil }
    var groups: [String] = []
    for index in 1..<match.numberOfRanges {
      let nsRange = match.range(at: index)
      guard nsRange.location != NSNotFound, let range = Range(nsRange, in: text) else {
        return nil
      }
      groups.append(String(text[range]))
    }
    return groups
  }

  private static func matchCalendarEvent(
    cleaned: String,
    folded: String,
    language: VoiceLanguage,
    now: Date,
    calendar: Calendar
  ) -> VoiceIntent? {
    let prefixes = [
      "dodaj wydarzenie do kalendarza", "dodaj do kalendarza", "dodaj spotkanie",
      "nowe wydarzenie", "nowe spotkanie", "wydarzenie", "spotkanie", "kalendarz", "umow",
      "add calendar event", "add event to calendar", "add to calendar", "create event",
      "schedule a meeting", "schedule meeting", "schedule event", "schedule",
      "calendar event", "new meeting", "new event", "meeting", "event", "calendar",
    ]
    guard let remainder = stripLeadingPrefix(original: cleaned, folded: folded, prefixes: prefixes)
    else { return nil }

    let stripped = stripFillerPrefix(remainder)
    let dateResult = VoiceRelativeDateParser.extract(from: stripped, now: now, calendar: calendar)
    let rawTitle = dateResult?.remainingText ?? stripped
    let title = cleanActionTitle(rawTitle, fallback: language == .polish ? "Spotkanie" : "Event")
    let startDate = dateResult?.date
    let endDate = startDate.flatMap { calendar.date(byAdding: .minute, value: 30, to: $0) }

    return VoiceIntent(
      kind: .calendarEvent,
      title: title,
      date: startDate,
      endDate: endDate,
      isAllDay: false,
      language: language,
      rawTranscript: cleaned,
      source: .ruleBased
    )
  }

  private static func matchReminder(
    cleaned: String,
    folded: String,
    language: VoiceLanguage,
    now: Date,
    calendar: Calendar
  ) -> VoiceIntent? {
    let prefixes = [
      "dodaj przypomnienie", "przypomnienie", "przypomnij mi", "przypomnij",
      "add reminder", "add a reminder", "create reminder", "remind me to", "remind me",
      "reminder to", "reminder", "remind",
    ]
    guard let remainder = stripLeadingPrefix(original: cleaned, folded: folded, prefixes: prefixes)
    else { return nil }

    let stripped = stripFillerPrefix(remainder)
    let dateResult = VoiceRelativeDateParser.extract(from: stripped, now: now, calendar: calendar)
    let title = cleanActionTitle(dateResult?.remainingText ?? stripped, fallback: "")
    guard !title.isEmpty else { return nil }

    return VoiceIntent(
      kind: .reminder,
      title: title,
      date: dateResult?.date,
      language: language,
      rawTranscript: cleaned,
      source: .ruleBased
    )
  }

  private static func matchTask(
    cleaned: String,
    folded: String,
    language: VoiceLanguage,
    now: Date,
    calendar: Calendar
  ) -> VoiceIntent? {
    let prefixes = [
      "dodaj zadanie", "nowe zadanie", "zadanie",
      "add a task", "add task", "new task", "create task", "task", "to-do", "todo",
    ]
    guard let remainder = stripLeadingPrefix(original: cleaned, folded: folded, prefixes: prefixes)
    else { return nil }

    let stripped = stripFillerPrefix(remainder)
    let dateResult = VoiceRelativeDateParser.extract(from: stripped, now: now, calendar: calendar)
    let title = cleanActionTitle(dateResult?.remainingText ?? stripped, fallback: "")
    guard !title.isEmpty else { return nil }

    return VoiceIntent(
      kind: .task,
      title: title,
      date: dateResult?.date,
      language: language,
      rawTranscript: cleaned,
      source: .ruleBased
    )
  }

  private static func matchQuickNote(
    cleaned: String,
    folded: String,
    language: VoiceLanguage
  ) -> VoiceIntent? {
    let prefixes = [
      "dodaj notatke", "zapisz notatke", "nowa notatka", "notatka", "notatke", "zanotuj",
      "add a quick note", "add quick note", "quick note", "add a note", "add note",
      "take a note", "new note", "jot down", "note",
    ]
    guard let remainder = stripLeadingPrefix(original: cleaned, folded: folded, prefixes: prefixes)
    else { return nil }

    let noteText = cleanActionTitle(stripFillerPrefix(remainder), fallback: "")
    guard !noteText.isEmpty else { return nil }

    return VoiceIntent(
      kind: .quickNote,
      title: VoiceTextSanitizer.cleanField(noteText, maxLength: VoiceIntent.maxTitleLength),
      notes: VoiceTextSanitizer.cleanField(noteText, maxLength: VoiceIntent.maxNotesLength),
      language: language,
      rawTranscript: cleaned,
      source: .ruleBased
    )
  }

  // MARK: Prefix helpers

  private static func matchPrefix(_ folded: String, candidates: [String]) -> String? {
    for candidate in candidates.sorted(by: { $0.count > $1.count }) {
      if folded == candidate || folded.hasPrefix(candidate + " ")
        || folded.hasPrefix(candidate + ":") || folded.hasPrefix(candidate + ",")
      {
        return candidate
      }
    }
    return nil
  }

  private static func stripLeadingPrefix(
    original: String,
    folded: String,
    prefixes: [String]
  ) -> String? {
    guard let matched = matchPrefix(folded, candidates: prefixes) else { return nil }
    let tokenCount = matched.split(separator: " ").count
    let originalTokens = original.split(whereSeparator: { $0.isWhitespace })
    guard tokenCount <= originalTokens.count else { return "" }
    return originalTokens.dropFirst(tokenCount).joined(separator: " ")
  }

  private static func stripFillerPrefix(_ text: String) -> String {
    var result = text.trimmingCharacters(in: CharacterSet(charactersIn: " :,-"))
    let fillers = ["ze ", "że ", "abym ", "aby ", "o ", "to ", "that ", "mi ", "na "]
    var changed = true
    while changed {
      changed = false
      let folded = VoiceTextSanitizer.foldForMatching(result)
      for filler in fillers {
        let foldedFiller = VoiceTextSanitizer.foldForMatching(filler)
        if folded.hasPrefix(foldedFiller) {
          let dropCount = filler.count
          guard dropCount <= result.count else { continue }
          let start = result.index(result.startIndex, offsetBy: dropCount)
          let rest = String(result[start...]).trimmingCharacters(
            in: CharacterSet(charactersIn: " :,-"))
          // Preserve Polish time prepositions ("o 14:30", "na 15:00", "o noon/południe") so
          // VoiceRelativeDateParser still sees them.
          if (foldedFiller == "o " || foldedFiller == "na ") && startsWithClockToken(rest) {
            continue
          }
          result = rest
          changed = true
          break
        }
      }
    }
    return result
  }

  private static func startsWithClockToken(_ text: String) -> Bool {
    guard let first = text.split(whereSeparator: { $0.isWhitespace }).first else { return false }
    let folded = VoiceTextSanitizer.foldForMatching(
      first.trimmingCharacters(in: CharacterSet(charactersIn: ",.;!?")))
    if folded == "noon" || folded == "midnight" || folded == "poludnie" || folded == "polnoc" {
      return true
    }
    return folded.first?.isNumber == true
  }

  private static func cleanActionTitle(_ text: String, fallback: String) -> String {
    let trimmed = VoiceTextSanitizer.cleanField(
      text.trimmingCharacters(in: CharacterSet(charactersIn: " :,-.")),
      maxLength: VoiceIntent.maxTitleLength
    )
    return trimmed.isEmpty ? fallback : trimmed
  }
}
