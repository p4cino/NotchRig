import Foundation
import Testing

@testable import PluginVoiceCapture

struct VoiceCaptureIntentParserTests {
  private let parser = RuleBasedVoiceIntentParser()

  private func makeCalendar(timeZoneID: String = "Europe/Warsaw") -> Calendar {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: timeZoneID)!
    return cal
  }

  private func makeDate(
    year: Int = 2026,
    month: Int = 5,
    day: Int = 10,
    hour: Int = 10,
    minute: Int = 0,
    calendar: Calendar
  ) -> Date {
    var comps = DateComponents()
    comps.year = year
    comps.month = month
    comps.day = day
    comps.hour = hour
    comps.minute = minute
    comps.second = 0
    return calendar.date(from: comps)!
  }

  // MARK: Polish actions & relative dates

  @Test func parsesPolishReminderWithMinutes() throws {
    let cal = makeCalendar()
    let now = makeDate(hour: 10, minute: 0, calendar: cal)
    let intent = try parser.parseSync(
      "Przypomnij mi za 15 minut kupić mleko",
      language: .auto,
      now: now,
      calendar: cal
    )
    #expect(intent.kind == .reminder)
    #expect(intent.language == .polish)
    #expect(intent.title == "kupić mleko")
    #expect(intent.date == makeDate(hour: 10, minute: 15, calendar: cal))
    #expect(!intent.requiresConfirmation)
  }

  @Test func parsesPolishReminderWithHourAndWordNumber() throws {
    let cal = makeCalendar()
    let now = makeDate(hour: 10, minute: 0, calendar: cal)
    let oneHour = try parser.parseSync(
      "Przypomnij za godzinę zadzwonić do Anny",
      language: .polish,
      now: now,
      calendar: cal
    )
    #expect(oneHour.date == makeDate(hour: 11, minute: 0, calendar: cal))

    let halfHour = try parser.parseSync(
      "Przypomnij za pół godziny wysłać maila",
      language: .polish,
      now: now,
      calendar: cal
    )
    #expect(halfHour.date == makeDate(hour: 10, minute: 30, calendar: cal))
  }

  @Test func parsesPolishCalendarEventTomorrowAndPojutrze() throws {
    let cal = makeCalendar()
    let now = makeDate(day: 10, hour: 10, minute: 0, calendar: cal)

    let tomorrow = try parser.parseSync(
      "Spotkanie z zespołem jutro o 14:30",
      language: .auto,
      now: now,
      calendar: cal
    )
    #expect(tomorrow.kind == .calendarEvent)
    #expect(tomorrow.requiresConfirmation)
    #expect(tomorrow.date == makeDate(day: 11, hour: 14, minute: 30, calendar: cal))
    #expect(tomorrow.endDate == makeDate(day: 11, hour: 15, minute: 0, calendar: cal))

    let pojutrze = try parser.parseSync(
      "Wydarzenie Dentysta pojutrze o 9",
      language: .polish,
      now: now,
      calendar: cal
    )
    #expect(pojutrze.kind == .calendarEvent)
    #expect(pojutrze.date == makeDate(day: 12, hour: 9, minute: 0, calendar: cal))

    let leadingTimeReminder = try parser.parseSync(
      "Przypomnij mi o 14:30 kupić mleko",
      language: .polish,
      now: now,
      calendar: cal
    )
    #expect(leadingTimeReminder.kind == .reminder)
    #expect(leadingTimeReminder.date == makeDate(day: 10, hour: 14, minute: 30, calendar: cal))
    #expect(leadingTimeReminder.title == "kupić mleko")

    let leadingTimeEvent = try parser.parseSync(
      "Spotkanie o 15:00 z Anną",
      language: .polish,
      now: now,
      calendar: cal
    )
    #expect(leadingTimeEvent.kind == .calendarEvent)
    #expect(leadingTimeEvent.date == makeDate(day: 10, hour: 15, minute: 0, calendar: cal))
    #expect(leadingTimeEvent.requiresConfirmation)
  }

  @Test func parsesPolishTaskNoteTimerBookmarkKeepAwake() throws {
    let cal = makeCalendar()
    let now = makeDate(day: 10, hour: 10, minute: 0, calendar: cal)

    let task = try parser.parseSync(
      "Dodaj zadanie dzisiaj napisać raport",
      language: .auto,
      now: now,
      calendar: cal
    )
    #expect(task.kind == .task)
    #expect(task.title == "napisać raport")
    #expect(!task.requiresConfirmation)

    let note = try parser.parseSync(
      "Zanotuj świetny pomysł na aplikację",
      language: .auto,
      now: now,
      calendar: cal
    )
    #expect(note.kind == .quickNote)
    #expect(note.notes == "świetny pomysł na aplikację")
    #expect(!note.requiresConfirmation)

    let timer = try parser.parseSync(
      "Włącz pomodoro",
      language: .auto,
      now: now,
      calendar: cal
    )
    #expect(timer.kind == .timer)
    #expect(timer.timerKind == .pomodoro)

    let bookmark = try parser.parseSync(
      "Zapisz zakładkę",
      language: .auto,
      now: now,
      calendar: cal
    )
    #expect(bookmark.kind == .bookmark)
    #expect(bookmark.requiresConfirmation)

    let awake = try parser.parseSync(
      "Nie usypiaj przez 30 minut",
      language: .auto,
      now: now,
      calendar: cal
    )
    #expect(awake.kind == .keepAwake)
    #expect(awake.keepAwakeAction == .thirtyMinutes)
    #expect(awake.requiresConfirmation)

    let awakeOff = try parser.parseSync(
      "Wyłącz keep awake",
      language: .polish,
      now: now,
      calendar: cal
    )
    #expect(awakeOff.kind == .keepAwake)
    #expect(awakeOff.keepAwakeAction == .stop)
    #expect(awakeOff.requiresConfirmation)
  }

  // MARK: English actions & relative dates

  @Test func parsesEnglishAllSevenActions() throws {
    let cal = makeCalendar(timeZoneID: "UTC")
    let now = makeDate(day: 10, hour: 16, minute: 0, calendar: cal)

    let reminder = try parser.parseSync(
      "Remind me in 20 minutes to stretch",
      language: .auto,
      now: now,
      calendar: cal
    )
    #expect(reminder.kind == .reminder)
    #expect(reminder.language == .english)
    #expect(reminder.date == makeDate(day: 10, hour: 16, minute: 20, calendar: cal))

    // "at 3pm" when now is 16:00 rolls over to tomorrow 15:00.
    let event = try parser.parseSync(
      "Schedule meeting Design review at 3pm",
      language: .english,
      now: now,
      calendar: cal
    )
    #expect(event.kind == .calendarEvent)
    #expect(event.requiresConfirmation)
    #expect(event.date == makeDate(day: 11, hour: 15, minute: 0, calendar: cal))

    let tomorrowNoon = try parser.parseSync(
      "Calendar event Lunch tomorrow at noon",
      language: .english,
      now: now,
      calendar: cal
    )
    #expect(tomorrowNoon.date == makeDate(day: 11, hour: 12, minute: 0, calendar: cal))

    let task = try parser.parseSync(
      "Add task ship release today",
      language: .english,
      now: now,
      calendar: cal
    )
    #expect(task.kind == .task)
    #expect(task.title == "ship release")

    let note = try parser.parseSync(
      "Quick note check CI budget",
      language: .english,
      now: now,
      calendar: cal
    )
    #expect(note.kind == .quickNote)
    #expect(note.notes == "check CI budget")

    let timer = try parser.parseSync(
      "Start focus timer",
      language: .english,
      now: now,
      calendar: cal
    )
    #expect(timer.kind == .timer)
    #expect(timer.timerKind == .focus)

    let bookmark = try parser.parseSync(
      "Save current tab",
      language: .english,
      now: now,
      calendar: cal
    )
    #expect(bookmark.kind == .bookmark)
    #expect(bookmark.requiresConfirmation)

    let awake = try parser.parseSync(
      "Keep awake for 1 hour",
      language: .english,
      now: now,
      calendar: cal
    )
    #expect(awake.kind == .keepAwake)
    #expect(awake.keepAwakeAction == .oneHour)
    #expect(awake.requiresConfirmation)
  }

  @Test func emptyAndUnrecognizedInputThrow() {
    let cal = makeCalendar()
    let now = makeDate(calendar: cal)
    #expect(throws: VoiceCaptureError.emptyTranscript) {
      try parser.parseSync("   \n\t ", language: .auto, now: now, calendar: cal)
    }
    #expect(throws: VoiceCaptureError.unrecognizedIntent) {
      try parser.parseSync("blah blah random words", language: .auto, now: now, calendar: cal)
    }
  }

  // MARK: VoiceIntentDTO validation & confirmation invariant

  @Test func dtoRejectsConfirmationTamperingUnknownKeysAndBadDates() throws {
    let cal = makeCalendar(timeZoneID: "UTC")
    let now = makeDate(year: 2026, month: 5, day: 10, calendar: cal)

    let tampered = #"{"action":"calendarEvent","title":"Sync","requiresConfirmation":false}"#
    #expect(throws: VoiceIntentDTOValidator.ValidationError.unexpectedKey("requiresConfirmation")) {
      try VoiceIntentDTOValidator.decodeAndValidate(
        tampered, language: .english, rawTranscript: "sync", now: now, calendar: cal)
    }

    let noTZ = #"{"action":"reminder","title":"Call","date":"2026-05-11T10:00:00"}"#
    #expect(throws: VoiceIntentDTOValidator.ValidationError.invalidDate) {
      try VoiceIntentDTOValidator.decodeAndValidate(
        noTZ, language: .english, rawTranscript: "call", now: now, calendar: cal)
    }

    let farFuture = #"{"action":"reminder","title":"Call","date":"2099-05-11T10:00:00Z"}"#
    #expect(throws: VoiceIntentDTOValidator.ValidationError.dateOutOfRange) {
      try VoiceIntentDTOValidator.decodeAndValidate(
        farFuture, language: .english, rawTranscript: "call", now: now, calendar: cal)
    }

    let validEvent =
      #"{"action":"calendarEvent","title":"Retro\u202E","date":"2026-05-11T10:00:00Z"}"#
    let intent = try VoiceIntentDTOValidator.decodeAndValidate(
      validEvent, language: .english, rawTranscript: "retro", now: now, calendar: cal)
    #expect(intent.kind == .calendarEvent)
    #expect(intent.title == "Retro")
    #expect(intent.requiresConfirmation)
    #expect(intent.source == .foundationModels)
  }

  @Test func preferencesDefaultHotkeyEnabledToFalseEvenOnCorruptData() throws {
    let corrupt = Data(#"{"hotkeyEnabled":"yes","confirmationTimeoutSeconds":999}"#.utf8)
    let decoded = try JSONDecoder().decode(VoiceCapturePreferences.self, from: corrupt)
    #expect(decoded.hotkeyEnabled == false)
    #expect(decoded.confirmationTimeoutSeconds == 120)
  }
}
