import Foundation
import Testing

@testable import PluginWeather

struct OpenMeteoParsingTests {
  private func parse(_ text: String) throws -> Forecast {
    try OpenMeteo.parseForecast(Data(text.utf8))
  }

  @Test func readsARealShapedForecastAndIgnoresUnknownFields() throws {
    let forecast = try parse(WeatherFixtures.berlin)

    #expect(forecast.current == CurrentWeather(temperatureC: 3.4, code: 3, isDay: true))
    #expect(forecast.utcOffsetSeconds == 3600)
    #expect(forecast.days.count == 4)
    #expect(forecast.days[0].date == DayStamp(year: 2026, month: 12, day: 26))
    #expect(forecast.days[1].code == 61)
    #expect(forecast.days[1].highC == 6.0)
    #expect(forecast.days[3].lowC == -6.3)
    #expect(forecast.days[1].precipitationChance == 80)
  }

  @Test func nullsAndUnknownCodesBecomeNilInsteadOfFailing() throws {
    let forecast = try parse(WeatherFixtures.nightWithGaps)

    #expect(forecast.current?.temperatureC == -7.25)
    #expect(forecast.current?.isDay == false)
    // 123 is not a WMO code the plugin knows; the code is kept and mapped to "unknown".
    #expect(forecast.current?.code == 123)
    #expect(WeatherCondition(code: forecast.current?.code) == .unknown)
    #expect(forecast.utcOffsetSeconds == -18000)
    #expect(forecast.days.map(\.code) == [123, nil, 95])
    #expect(forecast.days.map(\.highC) == [-3.0, nil, 2.0])
    #expect(forecast.days.map(\.lowC) == [-9.5, -8.0, nil])
    // A chance above 100 is damaged, not clamped.
    #expect(forecast.days.map(\.precipitationChance) == [nil, 20, nil])
  }

  @Test func aMissingCurrentBlockStillGivesTheDays() throws {
    let forecast = try parse(WeatherFixtures.currentMissing)

    #expect(forecast.current == nil)
    #expect(forecast.days.count == 2)
  }

  @Test func aMissingDailyBlockStillGivesTheCurrentTemperature() throws {
    let forecast = try parse(WeatherFixtures.dailyMissing)

    #expect(forecast.current?.temperatureC == 18.0)
    #expect(forecast.days.isEmpty)
    #expect(forecast.utcOffsetSeconds == 7200)
  }

  @Test func wrongTypesAndShortArraysAreToleratedFieldByField() throws {
    let forecast = try parse(WeatherFixtures.oddTypes)

    #expect(forecast.utcOffsetSeconds == 0)
    #expect(forecast.current?.temperatureC == nil)
    #expect(forecast.current?.code == 2)
    #expect(forecast.current?.isDay == true)
    // The bad date and the repeated date are skipped; arrays shorter than the day list leave nils.
    #expect(
      forecast.days.map(\.date) == [
        DayStamp(year: 2026, month: 12, day: 26), DayStamp(year: 2026, month: 12, day: 28),
      ])
    #expect(forecast.days.map(\.highC) == [10.0, 12.0])
    #expect(forecast.days.map(\.lowC) == [nil, nil])
    #expect(forecast.days.map(\.code) == [2, nil])
  }

  @Test func implausibleTemperaturesAreDropped() throws {
    let text = """
      {"current": {"temperature_2m": 999, "weather_code": 0, "is_day": 1},
       "daily": {"time": ["2026-12-26"], "temperature_2m_max": [1.5], "temperature_2m_min": [-200]}}
      """
    let forecast = try parse(text)

    #expect(forecast.current?.temperatureC == nil)
    #expect(forecast.days.first?.highC == 1.5)
    #expect(forecast.days.first?.lowC == nil)
  }

  @Test(arguments: [
    WeatherFixtures.nothingUsable, WeatherFixtures.errorObject, "", "null", "[]", "[1, 2]",
    "not json", "{}", "\"text\"", "{\"current\": 5, \"daily\": []}",
  ])
  func unusableAnswersAreBadResponses(_ text: String) {
    #expect(throws: WeatherError.badResponse) { try parse(text) }
  }

  // MARK: Geocoding

  @Test func readsSearchResultsAndSkipsUnusableRows() throws {
    let places = try OpenMeteo.parseGeocoding(Data(WeatherFixtures.berlinSearch.utf8))

    #expect(places.map(\.id) == [2_950_159, 5_083_330, 9])
    #expect(places[0].name == "Berlin")
    #expect(places[0].detail == "Berlin, Germany")
    #expect(places[1].detail == "New Hampshire, United States")
    // A row without region and country is still a place.
    #expect(places[2].detail == "")
    #expect(places[0].saved()?.id == "city:2950159")
  }

  @Test func noResultsKeyMeansNoMatch() throws {
    let places = try OpenMeteo.parseGeocoding(Data(WeatherFixtures.noResults.utf8))

    #expect(places.isEmpty)
  }

  @Test(arguments: ["", "nope", "[1]", "null"])
  func searchAnswersThatAreNotObjectsAreBadResponses(_ text: String) {
    #expect(throws: WeatherError.badResponse) {
      try OpenMeteo.parseGeocoding(Data(text.utf8))
    }
  }

  @Test func searchResultsAreCappedAndTheirTextIsCleaned() throws {
    let long = String(repeating: "x", count: 500)
    var rows = (1...20).map {
      "{\"id\": \($0), \"name\": \"City \($0)\", \"latitude\": 1.0, \"longitude\": 2.0}"
    }
    rows[0] =
      "{\"id\": 1, \"name\": \"Bad\\u0007 \\n name\", \"admin1\": \"\(long)\", \"latitude\": 1, \"longitude\": 2}"
    let text = "{\"results\": [\(rows.joined(separator: ","))]}"

    let places = try OpenMeteo.parseGeocoding(Data(text.utf8))

    #expect(places.count == OpenMeteo.geocodingResultCount)
    #expect(places[0].name == "Bad name")
    #expect(places[0].region?.count == WeatherText.maximumLength)
  }

  // MARK: Types

  @Test func dayStampParsesIsoDatesOnly() {
    #expect(DayStamp(isoDate: "2026-12-26") == DayStamp(year: 2026, month: 12, day: 26))
    #expect(DayStamp(isoDate: "2026-12-26T10:00") == DayStamp(year: 2026, month: 12, day: 26))
    #expect(DayStamp(isoDate: "2026-13-01") == nil)
    #expect(DayStamp(isoDate: "26-12-2026") == nil)
    #expect(DayStamp(isoDate: "") == nil)
    #expect(DayStamp(isoDate: "2026-1-5") == nil)
  }

  @Test func todayIsTheDayInThePlacesOwnZone() throws {
    // 2026-12-26 23:30 UTC is already the 27th in Berlin (+1) and still the 26th in Chicago (-6).
    let late = WeatherDates.noon.addingTimeInterval(11.5 * 3600)
    #expect(DayStamp(now: late, utcOffsetSeconds: 3600) == DayStamp(year: 2026, month: 12, day: 27))
    #expect(
      DayStamp(now: late, utcOffsetSeconds: -6 * 3600) == DayStamp(year: 2026, month: 12, day: 26))

    var forecast = try parse(WeatherFixtures.berlin)
    forecast.utcOffsetSeconds = 3600
    let upcoming = forecast.upcomingDays(now: late, limit: 4)
    // The 26th is over in Berlin, so the first row is the 27th, which is "today" there.
    #expect(upcoming.first?.date == DayStamp(year: 2026, month: 12, day: 27))
    #expect(upcoming.first.map { forecast.isToday($0, now: late) } == true)
    #expect(forecast.upcomingDays(now: late, limit: 2).count == 2)
  }

  @Test func weekdayDoesNotDependOnTheMacsTimeZone() {
    let day = DayStamp(year: 2026, month: 12, day: 26)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    // 2026-12-26 is a Saturday.
    #expect(day.map { calendar.component(.weekday, from: $0.noonUTC) } == 7)
  }
}
