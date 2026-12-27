import Foundation
import NotchPluginSDK
import Testing

@testable import PluginTeleprompter

struct TeleprompterPreferencesTests {
  private func decode(_ json: String) throws -> TeleprompterPreferences {
    try JSONDecoder().decode(TeleprompterPreferences.self, from: Data(json.utf8))
  }

  @Test func defaultsAreWithinTheirBounds() {
    let preferences = TeleprompterPreferences()
    #expect(TeleprompterLimits.speedRange.contains(preferences.speed))
    #expect(TeleprompterLimits.fontSizeRange.contains(preferences.fontSize))
    #expect(TeleprompterLimits.opacityRange.contains(preferences.opacity))
    #expect(!preferences.isMirrored)
    #expect(preferences.pausesOnHover)
  }

  @Test func roundTrips() throws {
    var preferences = TeleprompterPreferences()
    preferences.speed = 80
    preferences.fontSize = 24
    preferences.opacity = 0.5
    preferences.isMirrored = true
    preferences.pausesOnHover = false
    let data = try JSONEncoder().encode(preferences)
    #expect(try JSONDecoder().decode(TeleprompterPreferences.self, from: data) == preferences)
  }

  @Test func outOfRangeValuesAreClamped() throws {
    let preferences = try decode(#"{"speed": 9000, "fontSize": 1, "opacity": 0}"#)
    #expect(preferences.speed == TeleprompterLimits.speedRange.upperBound)
    #expect(preferences.fontSize == TeleprompterLimits.fontSizeRange.lowerBound)
    #expect(preferences.opacity == TeleprompterLimits.opacityRange.lowerBound)
  }

  @Test func aDamagedFieldFallsBackWithoutBreakingTheOthers() throws {
    let preferences = try decode(#"{"speed": "fast", "fontSize": 30, "isMirrored": 3}"#)
    #expect(preferences.speed == TeleprompterLimits.defaultSpeed)
    #expect(preferences.fontSize == 30)
    #expect(!preferences.isMirrored)
    #expect(preferences.pausesOnHover)
  }

  @Test func anEmptyObjectIsTheDefaults() throws {
    #expect(try decode("{}") == TeleprompterPreferences())
  }

  @Test func clampingHandlesNotFiniteValues() {
    #expect(TeleprompterLimits.clampFontSize(.nan) == TeleprompterLimits.defaultFontSize)
    #expect(TeleprompterLimits.clampOpacity(.infinity) == TeleprompterLimits.defaultOpacity)
    #expect(TeleprompterLimits.sanitizeLength(-1) == 0)
    #expect(TeleprompterLimits.sanitizeLength(.nan) == 0)
    #expect(TeleprompterLimits.sanitizeLength(12) == 12)
  }
}
