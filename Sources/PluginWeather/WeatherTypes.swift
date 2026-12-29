import Foundation

// MARK: Coordinates and places

/// A position rounded to two decimals, about 1.1 km.
///
/// This is the only coordinate type that can reach a forecast URL, so a more precise position
/// cannot be sent by accident. It is also what is stored: nothing finer than this ever exists
/// in the plugin.
struct RoundedCoordinate: Hashable, Codable, Sendable {
  let latitude: Double
  let longitude: Double

  /// `nil` for a value that is not finite or lies outside the globe.
  init?(latitude: Double, longitude: Double) {
    guard
      latitude.isFinite, longitude.isFinite,
      (-90.0...90.0).contains(latitude), (-180.0...180.0).contains(longitude)
    else { return nil }
    self.latitude = Self.rounded(latitude)
    self.longitude = Self.rounded(longitude)
  }

  /// Stored values are rounded again, so a damaged or hand-edited file cannot widen the precision.
  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let latitude = try container.decode(Double.self, forKey: .latitude)
    let longitude = try container.decode(Double.self, forKey: .longitude)
    guard let coordinate = Self(latitude: latitude, longitude: longitude) else {
      throw DecodingError.dataCorruptedError(
        forKey: .latitude, in: container, debugDescription: "Not a position")
    }
    self = coordinate
  }

  private static func rounded(_ value: Double) -> Double {
    let result = (value * 100).rounded() / 100
    // Never "-0.0": it would be sent and stored as a different position.
    return result == 0 ? 0 : result
  }

  /// Locale independent: `Double.description` always uses a point.
  var latitudeText: String { "\(latitude)" }
  var longitudeText: String { "\(longitude)" }
}

/// A place the user chose, either from the search results or with the location button.
struct SavedPlace: Hashable, Codable, Sendable {
  enum Kind: String, Codable, Sendable {
    case city
    /// A snapshot of one location fix. It is not refreshed until the user asks again.
    case located
  }

  /// `city:<geocoding id>` or `geo:<lat>,<lon>`. A forecast belongs to exactly one id.
  let id: String
  let name: String
  /// Region and country, or empty.
  let detail: String
  let coordinate: RoundedCoordinate
  let kind: Kind

  static func located(at coordinate: RoundedCoordinate) -> Self {
    Self(
      id: "geo:\(coordinate.latitudeText),\(coordinate.longitudeText)",
      name: L10n.string("Current location"), detail: "", coordinate: coordinate, kind: .located)
  }
}

/// A row of the geocoding answer.
struct GeoPlace: Hashable, Identifiable, Sendable {
  let id: Int
  let name: String
  let region: String?
  let country: String?
  let latitude: Double
  let longitude: Double

  /// "Region, Country", or whichever exists.
  var detail: String {
    [region, country].compactMap { $0 }.joined(separator: ", ")
  }

  /// `nil` when the coordinates are unusable.
  func saved() -> SavedPlace? {
    guard let coordinate = RoundedCoordinate(latitude: latitude, longitude: longitude) else {
      return nil
    }
    return SavedPlace(
      id: "city:\(id)", name: name, detail: detail, coordinate: coordinate, kind: .city)
  }
}

enum WeatherText {
  static let maximumLength = 80

  /// Text from a server: no control characters, trimmed, bounded. `nil` when nothing is left.
  static func clean(_ text: String?) -> String? {
    guard let text else { return nil }
    let kept = text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
    var result = String(String.UnicodeScalarView(kept))
      .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    if result.count > maximumLength {
      result = String(result.prefix(maximumLength)).trimmingCharacters(in: .whitespaces)
    }
    return result.isEmpty ? nil : result
  }
}

// MARK: Forecast

/// A calendar day as the place sees it.
struct DayStamp: Hashable, Comparable, Codable, Sendable {
  let year: Int
  let month: Int
  let day: Int

  private static let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
    return calendar
  }()

  init?(year: Int, month: Int, day: Int) {
    guard (1...12).contains(month), (1...31).contains(day), (1900...2200).contains(year) else {
      return nil
    }
    self.year = year
    self.month = month
    self.day = day
  }

  /// Parses "yyyy-MM-dd". Anything else is `nil`.
  init?(isoDate text: String) {
    let parts = text.prefix(10).split(separator: "-", omittingEmptySubsequences: false)
    guard
      text.count >= 10, parts.count == 3, parts[0].count == 4,
      let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2])
    else { return nil }
    self.init(year: year, month: month, day: day)
  }

  /// The day a place is in at `now`, from the place's offset to UTC.
  init(now: Date, utcOffsetSeconds: Int) {
    let components = Self.calendar.dateComponents(
      [.year, .month, .day], from: now.addingTimeInterval(TimeInterval(utcOffsetSeconds)))
    self.year = components.year ?? 1970
    self.month = components.month ?? 1
    self.day = components.day ?? 1
  }

  /// Noon UTC of the day. Formatting it in UTC gives the right weekday on any Mac.
  var noonUTC: Date {
    Self.calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))
      ?? Date(timeIntervalSince1970: 0)
  }

  static func < (lhs: Self, rhs: Self) -> Bool {
    (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
  }
}

struct CurrentWeather: Hashable, Codable, Sendable {
  var temperatureC: Double?
  var code: Int?
  var isDay: Bool
}

struct DayForecast: Hashable, Codable, Identifiable, Sendable {
  var date: DayStamp
  var code: Int?
  var highC: Double?
  var lowC: Double?
  /// 0 to 100.
  var precipitationChance: Int?

  var id: DayStamp { date }
}

struct Forecast: Hashable, Codable, Sendable {
  var current: CurrentWeather?
  var days: [DayForecast]
  /// Seconds between UTC and the place's local time when the forecast was made.
  var utcOffsetSeconds: Int

  /// The days from today on, in the place's own time, at most `limit`.
  func upcomingDays(now: Date, limit: Int) -> [DayForecast] {
    let today = DayStamp(now: now, utcOffsetSeconds: utcOffsetSeconds)
    return Array(days.filter { $0.date >= today }.prefix(limit))
  }

  func isToday(_ day: DayForecast, now: Date) -> Bool {
    day.date == DayStamp(now: now, utcOffsetSeconds: utcOffsetSeconds)
  }
}

/// The last good answer. It is stored, so a restart offline still has something to show.
struct CachedForecast: Hashable, Codable, Sendable {
  var place: SavedPlace
  var fetchedAt: Date
  var forecast: Forecast
}

// MARK: Units

enum TemperatureUnit: Hashable, Sendable {
  case celsius
  case fahrenheit
}

enum TemperatureUnitSetting: String, CaseIterable, Codable, Sendable {
  case automatic
  case celsius
  case fahrenheit

  func resolved(usesFahrenheitByDefault: Bool) -> TemperatureUnit {
    switch self {
    case .celsius: .celsius
    case .fahrenheit: .fahrenheit
    case .automatic: usesFahrenheitByDefault ? .fahrenheit : .celsius
    }
  }

  /// The Region setting of macOS can name a temperature unit; otherwise the measurement system
  /// decides (only the United States uses Fahrenheit as a rule).
  static func localeUsesFahrenheit(_ locale: Locale) -> Bool {
    let identifier = locale.identifier.lowercased()
    if identifier.contains("mu=fahrenheit") { return true }
    if identifier.contains("mu=celsius") { return false }
    return locale.measurementSystem == .us
  }
}

enum TemperatureFormat {
  /// Whole degrees, rounded half away from zero. Never "-0".
  static func degrees(_ celsius: Double, unit: TemperatureUnit) -> Int {
    let value = unit == .celsius ? celsius : celsius * 9 / 5 + 32
    // A damaged stored value must not trap the conversion.
    guard value.isFinite else { return 0 }
    return Int(min(max(value, -1000), 1000).rounded(.toNearestOrAwayFromZero))
  }

  /// "21°", or an em dash when there is no value.
  static func text(_ celsius: Double?, unit: TemperatureUnit) -> String {
    guard let celsius else { return "—" }
    return "\(degrees(celsius, unit: unit))°"
  }
}

// MARK: Preferences

struct WeatherPreferences: Hashable, Codable, Sendable {
  var unit: TemperatureUnitSetting = .automatic
  var place: SavedPlace?

  init() {}

  /// Tolerates missing and unknown values one by one.
  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    unit =
      (try? container.decodeIfPresent(TemperatureUnitSetting.self, forKey: .unit)) ?? .automatic
    place = try? container.decodeIfPresent(SavedPlace.self, forKey: .place)
  }
}
