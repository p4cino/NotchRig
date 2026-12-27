import Foundation

/// Bounds and defaults of the teleprompter.
enum TeleprompterLimits {
  /// Points per second. About 2 lines per second of 16 pt text at the top speed.
  static let speedRange: ClosedRange<Double> = 10...200
  static let defaultSpeed = 40.0

  static let fontSizeRange: ClosedRange<Double> = 12...40
  static let defaultFontSize = 18.0
  static let fontSizeStep = 2.0

  static let opacityRange: ClosedRange<Double> = 0.3...1
  static let defaultOpacity = 1.0

  /// Largest script in UTF-8 bytes. About 10,000 words, an hour of speech. SwiftUI lays the whole
  /// script out as one text, so a bound also keeps the layout cheap.
  static let maxScriptBytes = 64 * 1024

  /// Largest file that is read. The JSON escapes control characters and quotes, which can make
  /// a script at the limit several times longer.
  static let maxFileBytes = 512 * 1024

  /// Changes of a measured length below this many points are layout noise.
  static let layoutTolerance = 0.5

  static func clampSpeed(_ value: Double) -> Double {
    clamp(value, to: speedRange, fallback: defaultSpeed)
  }

  static func clampFontSize(_ value: Double) -> Double {
    clamp(value, to: fontSizeRange, fallback: defaultFontSize)
  }

  static func clampOpacity(_ value: Double) -> Double {
    clamp(value, to: opacityRange, fallback: defaultOpacity)
  }

  /// A measured length: finite and not negative.
  static func sanitizeLength(_ value: Double) -> Double {
    value.isFinite && value > 0 ? value : 0
  }

  private static func clamp(
    _ value: Double, to range: ClosedRange<Double>, fallback: Double
  ) -> Double {
    guard value.isFinite else { return fallback }
    return min(max(value, range.lowerBound), range.upperBound)
  }
}

/// What the user can set. Stored in the plugin's preferences; a damaged or out-of-range value
/// falls back to its default on its own and never breaks the others.
struct TeleprompterPreferences: Codable, Equatable, Sendable {
  var speed = TeleprompterLimits.defaultSpeed
  var fontSize = TeleprompterLimits.defaultFontSize
  var opacity = TeleprompterLimits.defaultOpacity
  var isMirrored = false
  var pausesOnHover = true

  init() {}

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    speed = TeleprompterLimits.clampSpeed(
      (try? container.decode(Double.self, forKey: .speed)) ?? TeleprompterLimits.defaultSpeed)
    fontSize = TeleprompterLimits.clampFontSize(
      (try? container.decode(Double.self, forKey: .fontSize)) ?? TeleprompterLimits.defaultFontSize)
    opacity = TeleprompterLimits.clampOpacity(
      (try? container.decode(Double.self, forKey: .opacity)) ?? TeleprompterLimits.defaultOpacity)
    isMirrored = (try? container.decode(Bool.self, forKey: .isMirrored)) ?? false
    pausesOnHover = (try? container.decode(Bool.self, forKey: .pausesOnHover)) ?? true
  }
}
