import Foundation
import Testing

@testable import PluginWeather

#if os(macOS)
  import AppKit
#endif

struct WeatherConditionTests {
  @Test(arguments: [
    (0, WeatherCondition.clear), (1, .mainlyClear), (2, .partlyCloudy), (3, .overcast),
    (45, .fog), (48, .fog), (51, .drizzle), (53, .drizzle), (55, .drizzle),
    (56, .freezingRain), (57, .freezingRain), (61, .rain), (63, .rain), (65, .heavyRain),
    (66, .freezingRain), (67, .freezingRain), (71, .snow), (73, .snow), (75, .snow), (77, .snow),
    (80, .showers), (81, .showers), (82, .showers), (85, .snowShowers), (86, .snowShowers),
    (95, .thunderstorm), (96, .hail), (99, .hail),
  ])
  func mapsEveryDocumentedCode(code: Int, expected: WeatherCondition) {
    #expect(WeatherCondition(code: code) == expected)
  }

  @Test(arguments: [nil, -1, 4, 10, 44, 60, 100, 123, 999])
  func anUnknownOrMissingCodeIsNeutral(code: Int?) {
    let condition = WeatherCondition(code: code)

    #expect(condition == .unknown)
    #expect(condition.symbol(isDay: true) == "thermometer.medium")
    #expect(condition.symbol(isDay: false) == "thermometer.medium")
  }

  @Test func skyConditionsDifferBetweenDayAndNight() {
    #expect(WeatherCondition.clear.symbol(isDay: true) == "sun.max")
    #expect(WeatherCondition.clear.symbol(isDay: false) == "moon.stars")
    #expect(WeatherCondition.partlyCloudy.symbol(isDay: true) == "cloud.sun")
    #expect(WeatherCondition.partlyCloudy.symbol(isDay: false) == "cloud.moon")
    #expect(WeatherCondition.showers.symbol(isDay: true) == "cloud.sun.rain")
    #expect(WeatherCondition.showers.symbol(isDay: false) == "cloud.moon.rain")
    // Rain does not care about the time of day.
    #expect(WeatherCondition.rain.symbol(isDay: true) == WeatherCondition.rain.symbol(isDay: false))
  }

  @Test func everyConditionHasATitleAndASymbol() {
    for condition in WeatherCondition.allCases {
      #expect(!condition.title.isEmpty)
      #expect(!condition.symbol(isDay: true).isEmpty)
      #expect(!condition.symbol(isDay: false).isEmpty)
    }
  }

  #if os(macOS)
    @Test func everySymbolExistsOnThisSystem() {
      for condition in WeatherCondition.allCases {
        for isDay in [true, false] {
          let name = condition.symbol(isDay: isDay)
          #expect(
            NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil,
            "\(name) is not an SF Symbol")
        }
      }
    }
  #endif
}

struct TemperatureUnitTests {
  @Test func automaticFollowsTheLocale() {
    #expect(TemperatureUnitSetting.localeUsesFahrenheit(Locale(identifier: "en_US")))
    #expect(!TemperatureUnitSetting.localeUsesFahrenheit(Locale(identifier: "pl_PL")))
    #expect(!TemperatureUnitSetting.localeUsesFahrenheit(Locale(identifier: "en_GB")))
    #expect(!TemperatureUnitSetting.localeUsesFahrenheit(Locale(identifier: "de_DE")))
  }

  @Test func theRegionsTemperatureChoiceOverridesTheMeasurementSystem() {
    #expect(TemperatureUnitSetting.localeUsesFahrenheit(Locale(identifier: "pl_PL@mu=fahrenheit")))
    #expect(!TemperatureUnitSetting.localeUsesFahrenheit(Locale(identifier: "en_US@mu=celsius")))
  }

  @Test func settingsOverrideAutomatic() {
    #expect(TemperatureUnitSetting.automatic.resolved(usesFahrenheitByDefault: true) == .fahrenheit)
    #expect(TemperatureUnitSetting.automatic.resolved(usesFahrenheitByDefault: false) == .celsius)
    #expect(TemperatureUnitSetting.celsius.resolved(usesFahrenheitByDefault: true) == .celsius)
    #expect(
      TemperatureUnitSetting.fahrenheit.resolved(usesFahrenheitByDefault: false) == .fahrenheit)
  }

  @Test func convertsAndRoundsHalfAwayFromZero() {
    #expect(TemperatureFormat.degrees(0, unit: .fahrenheit) == 32)
    #expect(TemperatureFormat.degrees(100, unit: .fahrenheit) == 212)
    #expect(TemperatureFormat.degrees(-40, unit: .fahrenheit) == -40)
    #expect(TemperatureFormat.degrees(20.5, unit: .celsius) == 21)
    #expect(TemperatureFormat.degrees(-20.5, unit: .celsius) == -21)
    #expect(TemperatureFormat.degrees(20.4, unit: .celsius) == 20)
    #expect(TemperatureFormat.degrees(36.6, unit: .fahrenheit) == 98)
  }

  @Test func damagedValuesDoNotTrapTheConversion() {
    #expect(TemperatureFormat.degrees(1e300, unit: .celsius) == 1000)
    #expect(TemperatureFormat.degrees(-1e300, unit: .fahrenheit) == -1000)
    #expect(TemperatureFormat.degrees(.nan, unit: .celsius) == 0)
    #expect(TemperatureFormat.degrees(.infinity, unit: .celsius) == 0)
  }

  @Test func neverShowsMinusZero() {
    #expect(TemperatureFormat.text(-0.2, unit: .celsius) == "0°")
    #expect(TemperatureFormat.text(-0.0, unit: .celsius) == "0°")
    #expect(TemperatureFormat.text(21.4, unit: .celsius) == "21°")
    #expect(TemperatureFormat.text(-3.6, unit: .celsius) == "-4°")
    #expect(TemperatureFormat.text(nil, unit: .celsius) == "—")
  }
}
