import Foundation

/// Open-Meteo's two public endpoints: what is asked, and how the answers are read.
///
/// There is no key and no account. Nothing but the query items built here is ever sent.
enum OpenMeteo {
  static let forecastHost = "api.open-meteo.com"
  static let geocodingHost = "geocoding-api.open-meteo.com"
  /// The only hosts the plugin talks to, compared exactly.
  static let allowedHosts: Set<String> = [forecastHost, geocodingHost]

  static let forecastDays = 4
  static let geocodingResultCount = 8
  static let searchLength = 2...80

  /// HTTPS, one of the two hosts, no credentials in the URL, the default port.
  static func isAllowed(_ url: URL) -> Bool {
    guard
      let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      components.scheme == "https",
      let host = components.host?.lowercased(), allowedHosts.contains(host),
      components.user == nil, components.password == nil, components.port == nil
    else { return false }
    return true
  }

  // MARK: Requests

  /// Today and the next days for one position. Always Celsius: units are a display choice, so
  /// switching them costs no request. `timezone=auto` makes the server pick the zone of the
  /// position, so nothing about the Mac's zone is sent.
  static func forecastURL(for coordinate: RoundedCoordinate) -> URL {
    url(
      host: forecastHost, path: "/v1/forecast",
      items: [
        ("latitude", coordinate.latitudeText),
        ("longitude", coordinate.longitudeText),
        ("current", "temperature_2m,weather_code,is_day"),
        (
          "daily",
          "weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max"
        ),
        ("forecast_days", "\(forecastDays)"),
        ("timezone", "auto"),
      ])
  }

  /// A city search. The language is fixed so that the locale does not leave the Mac.
  /// `nil` when the text is too short or too long.
  static func geocodingURL(query: String) -> URL? {
    guard let text = normalizedQuery(query) else { return nil }
    return url(
      host: geocodingHost, path: "/v1/search",
      items: [
        ("name", text),
        ("count", "\(geocodingResultCount)"),
        ("language", "en"),
        ("format", "json"),
      ])
  }

  /// Trimmed, whitespace collapsed, within `searchLength`.
  static func normalizedQuery(_ query: String) -> String? {
    let words = query.split(whereSeparator: \.isWhitespace)
    let text = words.joined(separator: " ")
    guard searchLength.contains(text.count) else { return nil }
    return text
  }

  private static let unreserved = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

  private static func encode(_ value: String) -> String {
    value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
  }

  private static func url(host: String, path: String, items: [(String, String)]) -> URL {
    var components = URLComponents()
    components.scheme = "https"
    components.host = host
    components.path = path
    // `URLComponents` leaves "+" alone, and servers read it as a space: encode everything that is
    // not unreserved ourselves.
    components.percentEncodedQuery = items.map { "\($0.0)=\(encode($0.1))" }.joined(separator: "&")
    // The components are built from constants and encoded values, so this cannot fail.
    return components.url ?? URL(fileURLWithPath: "/")
  }

  // MARK: Forecast

  /// Reads a forecast answer. Missing or damaged fields become `nil`; an answer with no usable
  /// temperature at all is `WeatherError.badResponse`.
  static func parseForecast(_ data: Data) throws -> Forecast {
    guard let payload = try? JSONDecoder().decode(ForecastPayload.self, from: data),
      !payload.isError
    else { throw WeatherError.badResponse }

    let current = payload.current.map {
      CurrentWeather(
        temperatureC: $0.temperature, code: $0.code, isDay: $0.isDay)
    }
    let days = payload.dailyRows()
    let hasTemperature = current?.temperatureC != nil
    guard hasTemperature || days.contains(where: { $0.highC != nil || $0.lowC != nil }) else {
      throw WeatherError.badResponse
    }
    return Forecast(
      current: current, days: days, utcOffsetSeconds: payload.utcOffsetSeconds)
  }

  /// Plausible air temperatures in Celsius. Anything else is a damaged value.
  private static let temperatureRange = -90.0...60.0

  fileprivate static func temperature(_ number: LenientNumber?) -> Double? {
    guard let value = number?.value, temperatureRange.contains(value) else { return nil }
    return value
  }

  fileprivate static func code(_ number: LenientNumber?) -> Int? {
    guard let value = number?.value, value.isFinite, value >= 0, value < 1000,
      let code = Int(exactly: value.rounded(.towardZero)), value == value.rounded()
    else { return nil }
    return code
  }

  fileprivate static func percent(_ number: LenientNumber?) -> Int? {
    guard let value = number?.value, value.isFinite, (0.0...100.0).contains(value) else {
      return nil
    }
    return Int(value.rounded())
  }

  /// Open-Meteo sends numbers, `null`, and for some fields 0 and 1 for booleans. Reading a
  /// value never throws, so one odd field cannot lose the whole answer.
  fileprivate struct LenientNumber: Decodable {
    let value: Double?

    init(from decoder: any Decoder) {
      guard let container = try? decoder.singleValueContainer() else {
        value = nil
        return
      }
      if let number = try? container.decode(Double.self), number.isFinite {
        value = number
      } else if let flag = try? container.decode(Bool.self) {
        value = flag ? 1 : 0
      } else {
        value = nil
      }
    }
  }

  private struct ForecastPayload: Decodable {
    struct Current: Decodable {
      let temperature: Double?
      let code: Int?
      let isDay: Bool

      enum CodingKeys: String, CodingKey {
        case temperature = "temperature_2m"
        case code = "weather_code"
        case isDay = "is_day"
      }

      init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        temperature = OpenMeteo.temperature(
          try? container.decode(LenientNumber.self, forKey: .temperature))
        code = OpenMeteo.code(try? container.decode(LenientNumber.self, forKey: .code))
        let day = try? container.decode(LenientNumber.self, forKey: .isDay)
        // An unknown day or night is shown as day.
        isDay = day?.value.map { $0 != 0 } ?? true
      }
    }

    struct Daily: Decodable {
      let time: [String?]
      let code: [LenientNumber]
      let high: [LenientNumber]
      let low: [LenientNumber]
      let precipitation: [LenientNumber]

      enum CodingKeys: String, CodingKey {
        case time
        case code = "weather_code"
        case high = "temperature_2m_max"
        case low = "temperature_2m_min"
        case precipitation = "precipitation_probability_max"
      }

      init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func list<Value: Decodable>(_ type: Value.Type, _ key: CodingKeys) -> [Value] {
          (try? container.decode([Value].self, forKey: key)) ?? []
        }
        time = (try? container.decode([String?].self, forKey: .time)) ?? []
        code = list(LenientNumber.self, .code)
        high = list(LenientNumber.self, .high)
        low = list(LenientNumber.self, .low)
        precipitation = list(LenientNumber.self, .precipitation)
      }
    }

    let current: Current?
    let daily: Daily?
    let utcOffsetSeconds: Int
    let isError: Bool

    enum CodingKeys: String, CodingKey {
      case current, daily, error
      case utcOffsetSeconds = "utc_offset_seconds"
    }

    init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      current = try? container.decodeIfPresent(Current.self, forKey: .current)
      daily = try? container.decodeIfPresent(Daily.self, forKey: .daily)
      let offset = try? container.decode(LenientNumber.self, forKey: .utcOffsetSeconds)
      // A day is never longer than 24 hours either side of UTC.
      if let seconds = offset?.value, abs(seconds) <= 86_400 {
        utcOffsetSeconds = Int(seconds)
      } else {
        utcOffsetSeconds = 0
      }
      isError = (try? container.decode(LenientNumber.self, forKey: .error))?.value == 1
    }

    func dailyRows() -> [DayForecast] {
      guard let daily else { return [] }
      func item(_ list: [LenientNumber], _ index: Int) -> LenientNumber? {
        list.indices.contains(index) ? list[index] : nil
      }
      var rows: [DayForecast] = []
      var seen: Set<DayStamp> = []
      for (index, text) in daily.time.enumerated() {
        guard let text, let date = DayStamp(isoDate: text), seen.insert(date).inserted else {
          continue
        }
        rows.append(
          DayForecast(
            date: date,
            code: OpenMeteo.code(item(daily.code, index)),
            highC: OpenMeteo.temperature(item(daily.high, index)),
            lowC: OpenMeteo.temperature(item(daily.low, index)),
            precipitationChance: OpenMeteo.percent(item(daily.precipitation, index))))
      }
      return rows.sorted { $0.date < $1.date }
    }
  }

  // MARK: Geocoding

  /// Reads a search answer. A missing `results` key means "no match", not an error.
  static func parseGeocoding(_ data: Data) throws -> [GeoPlace] {
    guard let payload = try? JSONDecoder().decode(GeocodingPayload.self, from: data) else {
      throw WeatherError.badResponse
    }
    var seen: Set<Int> = []
    var places: [GeoPlace] = []
    for row in payload.results {
      guard let place = row.place, seen.insert(place.id).inserted else { continue }
      places.append(place)
      if places.count == geocodingResultCount { break }
    }
    return places
  }

  private struct GeocodingPayload: Decodable {
    let results: [Row]

    enum CodingKeys: String, CodingKey { case results }

    init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      results = (try? container.decodeIfPresent([Row].self, forKey: .results)) ?? []
    }

    /// One result. A row that lacks an id, a name or a position decodes to `place == nil`.
    struct Row: Decodable {
      let place: GeoPlace?

      enum CodingKeys: String, CodingKey {
        case id, name, latitude, longitude, country, admin1
      }

      init(from decoder: any Decoder) {
        guard let container = try? decoder.container(keyedBy: CodingKeys.self),
          let id = (try? container.decode(LenientNumber.self, forKey: .id))?.value,
          let latitude = (try? container.decode(LenientNumber.self, forKey: .latitude))?.value,
          let longitude = (try? container.decode(LenientNumber.self, forKey: .longitude))?.value,
          let name = WeatherText.clean(try? container.decode(String.self, forKey: .name)),
          id.rounded() == id, let identifier = Int(exactly: id),
          RoundedCoordinate(latitude: latitude, longitude: longitude) != nil
        else {
          place = nil
          return
        }
        place = GeoPlace(
          id: identifier, name: name,
          region: WeatherText.clean(try? container.decode(String.self, forKey: .admin1)),
          country: WeatherText.clean(try? container.decode(String.self, forKey: .country)),
          latitude: latitude, longitude: longitude)
      }
    }
  }
}
