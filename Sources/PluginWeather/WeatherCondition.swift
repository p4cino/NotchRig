/// What a WMO weather interpretation code means for the user: a word and an icon.
///
/// Open-Meteo reports the codes of the WMO table 4677 subset: 0 to 3, 45, 48, 51 to 57, 61 to 67,
/// 71 to 77, 80 to 86 and 95 to 99. Anything else, or a missing code, is `.unknown` with a neutral
/// icon instead of a wrong guess.
enum WeatherCondition: Hashable, CaseIterable, Sendable {
  case clear
  case mainlyClear
  case partlyCloudy
  case overcast
  case fog
  case drizzle
  case rain
  case heavyRain
  case freezingRain
  case snow
  case showers
  case snowShowers
  case thunderstorm
  case hail
  case unknown

  init(code: Int?) {
    switch code {
    case 0: self = .clear
    case 1: self = .mainlyClear
    case 2: self = .partlyCloudy
    case 3: self = .overcast
    case 45, 48: self = .fog
    case 51, 53, 55: self = .drizzle
    case 56, 57, 66, 67: self = .freezingRain
    case 61, 63: self = .rain
    case 65: self = .heavyRain
    case 71, 73, 75, 77: self = .snow
    case 80, 81, 82: self = .showers
    case 85, 86: self = .snowShowers
    case 95: self = .thunderstorm
    case 96, 99: self = .hail
    default: self = .unknown
    }
  }

  var title: String {
    switch self {
    case .clear: L10n.string("Clear")
    case .mainlyClear: L10n.string("Mainly clear")
    case .partlyCloudy: L10n.string("Partly cloudy")
    case .overcast: L10n.string("Overcast")
    case .fog: L10n.string("Fog")
    case .drizzle: L10n.string("Drizzle")
    case .rain: L10n.string("Rain")
    case .heavyRain: L10n.string("Heavy rain")
    case .freezingRain: L10n.string("Freezing rain")
    case .snow: L10n.string("Snow")
    case .showers: L10n.string("Showers")
    case .snowShowers: L10n.string("Snow showers")
    case .thunderstorm: L10n.string("Thunderstorm")
    case .hail: L10n.string("Thunderstorm with hail")
    case .unknown: L10n.string("Weather")
    }
  }

  /// An SF Symbol name. Only the sky conditions and showers differ between day and night.
  func symbol(isDay: Bool) -> String {
    switch self {
    case .clear, .mainlyClear: isDay ? "sun.max" : "moon.stars"
    case .partlyCloudy: isDay ? "cloud.sun" : "cloud.moon"
    case .showers: isDay ? "cloud.sun.rain" : "cloud.moon.rain"
    case .overcast: "cloud"
    case .fog: "cloud.fog"
    case .drizzle: "cloud.drizzle"
    case .rain: "cloud.rain"
    case .heavyRain: "cloud.heavyrain"
    case .freezingRain: "cloud.sleet"
    case .snow, .snowShowers: "cloud.snow"
    case .thunderstorm: "cloud.bolt"
    case .hail: "cloud.bolt.rain"
    case .unknown: "thermometer.medium"
    }
  }
}
