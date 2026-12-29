import Foundation

@testable import PluginWeather

/// Answers shaped like the ones api.open-meteo.com and geocoding-api.open-meteo.com send, trimmed
/// of the fields the plugin does not read (units, elevation, generation time) except where a test
/// wants an unknown field to be ignored.
enum WeatherFixtures {
  /// 2026-12-26 in Berlin, with a few fields the plugin does not know.
  static let berlin = """
    {
      "latitude": 52.52, "longitude": 13.419998, "generationtime_ms": 0.05,
      "utc_offset_seconds": 3600, "timezone": "Europe/Berlin",
      "timezone_abbreviation": "GMT+1", "elevation": 38.0,
      "current_units": {"time": "iso8601", "interval": "seconds", "temperature_2m": "°C"},
      "current": {
        "time": "2026-12-26T14:15", "interval": 900,
        "temperature_2m": 3.4, "weather_code": 3, "is_day": 1
      },
      "daily_units": {"time": "iso8601", "weather_code": "wmo code"},
      "daily": {
        "time": ["2026-12-26", "2026-12-27", "2026-12-28", "2026-12-29"],
        "weather_code": [3, 61, 71, 0],
        "temperature_2m_max": [4.1, 6.0, 0.2, -1.5],
        "temperature_2m_min": [1.0, 2.5, -2.0, -6.3],
        "precipitation_probability_max": [10, 80, 60, 0]
      }
    }
    """

  /// A night, with `null`s where the service has no value, and a code the plugin does not know.
  static let nightWithGaps = """
    {
      "utc_offset_seconds": -18000,
      "current": {"temperature_2m": -7.25, "weather_code": 123, "is_day": 0},
      "daily": {
        "time": ["2026-12-26", "2026-12-27", "2026-12-28"],
        "weather_code": [123, null, 95],
        "temperature_2m_max": [-3.0, null, 2.0],
        "temperature_2m_min": [-9.5, -8.0, null],
        "precipitation_probability_max": [null, 20, 130]
      }
    }
    """

  static let currentMissing = """
    {
      "utc_offset_seconds": 0,
      "daily": {
        "time": ["2026-12-26", "2026-12-27"],
        "weather_code": [1, 2],
        "temperature_2m_max": [8.0, 9.0],
        "temperature_2m_min": [2.0, 3.0],
        "precipitation_probability_max": [0, 5]
      }
    }
    """

  static let dailyMissing = """
    {"utc_offset_seconds": 7200, "current": {"temperature_2m": 18.0, "weather_code": 0, "is_day": 1}}
    """

  /// Numbers as text, wrong types, arrays shorter than the day list.
  static let oddTypes = """
    {
      "utc_offset_seconds": "soon",
      "current": {"temperature_2m": "warm", "weather_code": 2.0, "is_day": true},
      "daily": {
        "time": ["2026-12-26", "not a date", "2026-12-28", "2026-12-28"],
        "weather_code": [2, 3],
        "temperature_2m_max": [10.0, 11.0, 12.0, 13.0],
        "temperature_2m_min": "cold"
      }
    }
    """

  static let nothingUsable = """
    {"utc_offset_seconds": 0, "current": {"weather_code": 3}, "daily": {"time": []}}
    """

  static let errorObject = """
    {"error": true, "reason": "Latitude must be in range of -90 to 90°. Given: 300.0."}
    """

  static let berlinSearch = """
    {
      "results": [
        {"id": 2950159, "name": "Berlin", "latitude": 52.52437, "longitude": 13.41053,
         "elevation": 74.0, "feature_code": "PPLC", "country_code": "DE", "admin1_id": 2950157,
         "timezone": "Europe/Berlin", "population": 3426354, "country_id": 2921044,
         "country": "Germany", "admin1": "Berlin"},
        {"id": 5083330, "name": "Berlin", "latitude": 44.46867, "longitude": -71.18508,
         "country_code": "US", "timezone": "America/New_York", "country": "United States",
         "admin1": "New Hampshire"},
        {"id": 2950159, "name": "Berlin (duplicate)", "latitude": 52.5, "longitude": 13.4},
        {"name": "No id", "latitude": 1.0, "longitude": 2.0},
        {"id": 7, "name": "No position"},
        {"id": 8, "name": "Nowhere", "latitude": 400.0, "longitude": 0.0},
        {"id": 9, "name": "Bare place", "latitude": 10.0, "longitude": 20.0}
      ],
      "generationtime_ms": 0.9
    }
    """

  static let noResults = """
    {"generationtime_ms": 0.4}
    """
}

/// Fixed moments. 2026-12-26 12:00 UTC, a Saturday.
enum WeatherDates {
  static let noon = Date(timeIntervalSince1970: 1_798_286_400)
}
