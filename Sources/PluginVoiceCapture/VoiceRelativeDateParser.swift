import Foundation

/// Parsed relative date/time result together with the original matched substrings removed from
/// the remaining command title.
struct ParsedRelativeDate: Equatable, Sendable {
  let date: Date
  let hasExplicitTime: Bool
  let remainingText: String
}

/// Pure Swift, DST-safe relative date/time parser supporting Polish and English expressions.
enum VoiceRelativeDateParser {
  private static let maxOffsetAmount = 1000

  private static let wordNumbers: [String: Int] = [
    // Polish
    "jeden": 1, "jedna": 1, "jedno": 1,
    "dwa": 2, "dwie": 2, "dwóch": 2, "dwoch": 2,
    "trzy": 3, "cztery": 4, "piec": 5, "szesc": 6, "siedem": 7, "osiem": 8, "dziewiec": 9,
    "dziesiec": 10, "pietnascie": 15, "dwadziescia": 20, "trzydziesci": 30, "czterdziesci": 40,
    // English
    "a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6,
    "seven": 7, "eight": 8, "nine": 9, "ten": 10, "fifteen": 15, "twenty": 20, "thirty": 30,
  ]

  /// Extracts a relative date and/or time expression from `text` relative to `now` in `calendar`.
  ///
  /// Uses `Calendar.date(byAdding:)` and `Calendar.date(bySettingHour:minute:second:of:)` so DST
  /// transitions are handled properly.
  static func extract(from text: String, now: Date, calendar: Calendar) -> ParsedRelativeDate? {
    let foldedTokens = tokenize(text)
    guard !foldedTokens.isEmpty else { return nil }

    var removedIndices = Set<Int>()
    var dayOffset: Int?
    var explicitTime: (hour: Int, minute: Int)?
    var relativeOffset: (component: Calendar.Component, value: Int)?

    // 1. Check relative duration offsets first ("za 15 minut", "za pół godziny", "in 20 minutes").
    if let match = matchRelativeOffset(tokens: foldedTokens) {
      relativeOffset = (match.component, match.value)
      removedIndices.formUnion(match.indices)
    }

    // 2. Check day keywords ("pojutrze", "jutro", "dzisiaj", "day after tomorrow", "tomorrow", "today").
    if relativeOffset == nil, let match = matchDayKeyword(tokens: foldedTokens) {
      dayOffset = match.offset
      removedIndices.formUnion(match.indices)
    }

    // 3. Check explicit time-of-day ("o 14:30", "at 3pm", "at noon", "at midnight").
    if relativeOffset == nil,
      let match = matchClockTime(tokens: foldedTokens, excluding: removedIndices)
    {
      explicitTime = (match.hour, match.minute)
      removedIndices.formUnion(match.indices)
    }

    guard relativeOffset != nil || dayOffset != nil || explicitTime != nil else {
      return nil
    }

    let resolved: Date?
    let hasExplicitTime: Bool

    if let relativeOffset {
      resolved = calendar.date(
        byAdding: relativeOffset.component, value: relativeOffset.value, to: now)
      hasExplicitTime = true
    } else if let dayOffset, let explicitTime {
      guard
        let baseDay = calendar.date(
          byAdding: .day, value: dayOffset, to: calendar.startOfDay(for: now))
      else { return nil }
      resolved = date(
        on: baseDay, hour: explicitTime.hour, minute: explicitTime.minute, calendar: calendar)
      hasExplicitTime = true
    } else if let dayOffset {
      let baseDay = calendar.date(
        byAdding: .day, value: dayOffset, to: calendar.startOfDay(for: now))
      if let baseDay {
        // Default to 09:00 for bare "jutro" / "tomorrow" reminders, preserving today's next hour?
        // Actually for bare day keywords return startOfDay so callers (tasks/events) know day cleanly.
        resolved = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: baseDay) ?? baseDay
      } else {
        resolved = nil
      }
      hasExplicitTime = false
    } else if let explicitTime {
      let today = calendar.startOfDay(for: now)
      if let candidate = date(
        on: today, hour: explicitTime.hour, minute: explicitTime.minute, calendar: calendar)
      {
        if candidate <= now {
          let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today
          resolved =
            date(
              on: tomorrow, hour: explicitTime.hour, minute: explicitTime.minute, calendar: calendar
            )
            ?? candidate
        } else {
          resolved = candidate
        }
      } else {
        resolved = nil
      }
      hasExplicitTime = true
    } else {
      resolved = nil
      hasExplicitTime = false
    }

    guard let finalDate = resolved else { return nil }

    let kept = foldedTokens.enumerated()
      .filter { !removedIndices.contains($0.offset) }
      .map(\.element.original)
      .joined(separator: " ")

    return ParsedRelativeDate(
      date: finalDate,
      hasExplicitTime: hasExplicitTime,
      remainingText: VoiceTextSanitizer.cleanField(kept, maxLength: VoiceIntent.maxTitleLength)
    )
  }

  // MARK: Tokenization

  private struct Token {
    let original: String
    let folded: String
  }

  private static func tokenize(_ text: String) -> [Token] {
    text.split { $0.isWhitespace }
      .map { slice in
        let raw = String(slice)
        let stripped = raw.trimmingCharacters(in: CharacterSet(charactersIn: ",.;!?"))
        return Token(original: raw, folded: VoiceTextSanitizer.foldForMatching(stripped))
      }
      .filter { !$0.folded.isEmpty }
  }

  // MARK: Matchers

  private static func matchRelativeOffset(
    tokens: [Token]
  ) -> (component: Calendar.Component, value: Int, indices: Range<Int>)? {
    for i in tokens.indices {
      let word = tokens[i].folded
      guard word == "za" || word == "in" else { continue }
      let next = i + 1
      guard next < tokens.count else { continue }

      // "za pol godziny" / "in half an hour"
      if word == "za", next + 1 < tokens.count, tokens[next].folded == "pol",
        tokens[next + 1].folded.hasPrefix("godzin")
      {
        return (.minute, 30, i..<(next + 2))
      }
      if word == "in", next + 2 < tokens.count, tokens[next].folded == "half",
        tokens[next + 1].folded == "an", tokens[next + 2].folded.hasPrefix("hour")
      {
        return (.minute, 30, i..<(next + 3))
      }
      if word == "in", next + 1 < tokens.count, tokens[next].folded == "half",
        tokens[next + 1].folded.hasPrefix("hour")
      {
        return (.minute, 30, i..<(next + 2))
      }

      // "za godzine" / "za minute" (implicit 1)
      if word == "za", let unit = parseDurationUnit(tokens[next].folded) {
        return (unit, 1, i..<(next + 1))
      }

      // "za <N> minut(y)" / "in <N> minutes"
      if next + 1 < tokens.count, let amount = parseAmount(tokens[next].folded),
        amount > 0, amount <= maxOffsetAmount,
        let unit = parseDurationUnit(tokens[next + 1].folded)
      {
        return (unit, amount, i..<(next + 2))
      }
    }
    return nil
  }

  private static func matchDayKeyword(tokens: [Token]) -> (offset: Int, indices: Range<Int>)? {
    for i in tokens.indices {
      let word = tokens[i].folded
      // English: "day after tomorrow"
      if word == "day", i + 2 < tokens.count,
        tokens[i + 1].folded == "after", tokens[i + 2].folded == "tomorrow"
      {
        return (2, i..<(i + 3))
      }
      // Polish
      if word == "pojutrze" { return (2, i..<(i + 1)) }
      if word == "jutro" { return (1, i..<(i + 1)) }
      if word == "dzis" || word == "dzisiaj" { return (0, i..<(i + 1)) }
      // English
      if word == "tomorrow" { return (1, i..<(i + 1)) }
      if word == "today" || word == "tonight" { return (0, i..<(i + 1)) }
    }
    return nil
  }

  private static func matchClockTime(
    tokens: [Token],
    excluding excluded: Set<Int>
  ) -> (hour: Int, minute: Int, indices: Range<Int>)? {
    for i in tokens.indices where !excluded.contains(i) {
      let word = tokens[i].folded
      guard word == "o" || word == "at" || word == "na" else { continue }
      let next = i + 1
      guard next < tokens.count, !excluded.contains(next) else { continue }
      let timeToken = tokens[next].folded

      if timeToken == "noon" || timeToken == "poludnie" {
        return (12, 0, i..<(next + 1))
      }
      if timeToken == "midnight" || timeToken == "polnoc" {
        return (0, 0, i..<(next + 1))
      }

      // Check optional trailing am/pm as separate token ("at 3 pm", "at 3:30 pm")
      let trailingMeridiem: String? =
        (next + 1 < tokens.count && !excluded.contains(next + 1))
        ? normalizeMeridiem(tokens[next + 1].folded)
        : nil

      if let parsed = parseClockToken(timeToken, trailingMeridiem: trailingMeridiem) {
        let end = parsed.consumedTrailingMeridiem ? (next + 2) : (next + 1)
        return (parsed.hour, parsed.minute, i..<end)
      }
    }
    return nil
  }

  private static func parseClockToken(
    _ token: String,
    trailingMeridiem: String?
  ) -> (hour: Int, minute: Int, consumedTrailingMeridiem: Bool)? {
    var core = token
    var meridiem: String?
    var consumedTrailing = false

    if core.hasSuffix("am") {
      meridiem = "am"
      core = String(core.dropLast(2))
    } else if core.hasSuffix("pm") {
      meridiem = "pm"
      core = String(core.dropLast(2))
    } else if let trailingMeridiem {
      meridiem = trailingMeridiem
      consumedTrailing = true
    }

    let parts = core.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 1 || parts.count == 2 else { return nil }
    guard let rawHour = Int(parts[0]) else { return nil }
    let minute = parts.count == 2 ? Int(parts[1]) : 0
    guard let minute, (0...59).contains(minute) else { return nil }

    let hour: Int
    if let meridiem {
      guard (1...12).contains(rawHour) else { return nil }
      if meridiem == "am" {
        hour = rawHour == 12 ? 0 : rawHour
      } else {
        hour = rawHour == 12 ? 12 : rawHour + 12
      }
    } else {
      guard (0...23).contains(rawHour) else { return nil }
      hour = rawHour
    }
    return (hour, minute, consumedTrailing)
  }

  private static func normalizeMeridiem(_ token: String) -> String? {
    let cleaned = token.replacingOccurrences(of: ".", with: "")
    if cleaned == "am" { return "am" }
    if cleaned == "pm" { return "pm" }
    return nil
  }

  private static func parseAmount(_ token: String) -> Int? {
    if let number = Int(token) { return number }
    return wordNumbers[token]
  }

  private static func parseDurationUnit(_ token: String) -> Calendar.Component? {
    if token == "min" || token == "mins" || token.hasPrefix("minut") {
      return .minute
    }
    if token == "h" || token == "hr" || token == "hrs" || token.hasPrefix("hour")
      || token.hasPrefix("godzin")
    {
      return .hour
    }
    if token == "d" || token.hasPrefix("day") || token == "dzien" || token.hasPrefix("dni") {
      return .day
    }
    return nil
  }

  private static func date(
    on day: Date,
    hour: Int,
    minute: Int,
    calendar: Calendar
  ) -> Date? {
    var comps = calendar.dateComponents([.year, .month, .day], from: day)
    comps.hour = hour
    comps.minute = minute
    comps.second = 0
    return calendar.date(from: comps)
  }
}
