import Foundation

/// Display and clipboard representation formats for sampled colors.
public enum ColorFormat: String, CaseIterable, Codable, Sendable {
  case hex
  case hexAlpha
  case rgb
  case hsl

  public var displayName: String {
    switch self {
    case .hex: "HEX"
    case .hexAlpha: "HEX8"
    case .rgb: "RGB"
    case .hsl: "HSL"
    }
  }
}

/// WCAG 2.1 contrast conformance rating for text against a background.
public enum WCAGGrade: String, Equatable, Sendable {
  case aaa
  case aa
  case aaLarge
  case fail

  public var label: String {
    switch self {
    case .aaa: "AAA"
    case .aa: "AA"
    case .aaLarge: L10n.string("AA Large")
    case .fail: L10n.string("Fail")
    }
  }

  public static func grade(for ratio: Double) -> WCAGGrade {
    if ratio >= 7.0 { return .aaa }
    if ratio >= 4.5 { return .aa }
    if ratio >= 3.0 { return .aaLarge }
    return .fail
  }
}

/// HSL components derived from sRGB values.
public struct HSLComponents: Equatable, Sendable {
  /// Hue in degrees, `0..<360`.
  public let hue: Int
  /// Saturation percentage, `0...100`.
  public let saturation: Int
  /// Lightness percentage, `0...100`.
  public let lightness: Int
}

/// Clamped sRGB color value with exact formatting, WCAG contrast, and bounded swatch history.
public struct ColorValue: Equatable, Hashable, Codable, Sendable {
  public static let maxRecentSwatches = 12

  public static let white = ColorValue(red: 1, green: 1, blue: 1, alpha: 1)
  public static let black = ColorValue(red: 0, green: 0, blue: 0, alpha: 1)

  public let red: Double
  public let green: Double
  public let blue: Double
  public let alpha: Double

  public init(red: Double, green: Double, blue: Double, alpha: Double = 1.0) {
    self.red = Self.clampUnit(red)
    self.green = Self.clampUnit(green)
    self.blue = Self.clampUnit(blue)
    self.alpha = Self.clampUnit(alpha)
  }

  /// Creates a color from 8-bit integer channels (`0...255`).
  public init(red8: Int, green8: Int, blue8: Int, alpha8: Int = 255) {
    self.init(
      red: Double(max(0, min(255, red8))) / 255.0,
      green: Double(max(0, min(255, green8))) / 255.0,
      blue: Double(max(0, min(255, blue8))) / 255.0,
      alpha: Double(max(0, min(255, alpha8))) / 255.0
    )
  }

  /// Returns a finite unit value in `0...1`, treating `NaN` and `-Infinity` as `0` and `+Infinity` as `1`.
  static func clampUnit(_ value: Double) -> Double {
    guard value.isFinite else {
      return value == .infinity ? 1.0 : 0.0
    }
    return min(1.0, max(0.0, value))
  }

  public var red8: Int { Self.toByte(red) }
  public var green8: Int { Self.toByte(green) }
  public var blue8: Int { Self.toByte(blue) }
  public var alpha8: Int { Self.toByte(alpha) }

  private static func toByte(_ component: Double) -> Int {
    let clamped = clampUnit(component)
    return Int((clamped * 255.0).rounded())
  }

  /// Uppercase `#RRGGBB` string.
  public var hex: String {
    String(format: "#%02X%02X%02X", red8, green8, blue8)
  }

  /// Uppercase `#RRGGBBAA` string.
  public var hexWithAlpha: String {
    String(format: "#%02X%02X%02X%02X", red8, green8, blue8, alpha8)
  }

  /// CSS `rgb(R, G, B)` or `rgba(R, G, B, A)` string when alpha < 1.
  public var rgbString: String {
    if alpha8 < 255 {
      let a = (Double(alpha8) / 255.0 * 100.0).rounded() / 100.0
      return String(format: "rgba(%d, %d, %d, %.2g)", red8, green8, blue8, a)
    }
    return "rgb(\(red8), \(green8), \(blue8))"
  }

  /// Converts quantized sRGB bytes into integer HSL components.
  public var hslComponents: HSLComponents {
    let r = Double(red8) / 255.0
    let g = Double(green8) / 255.0
    let b = Double(blue8) / 255.0

    let maxC = max(r, max(g, b))
    let minC = min(r, min(g, b))
    let delta = maxC - minC
    let l = (maxC + minC) / 2.0

    let s: Double
    if delta == 0 {
      s = 0
    } else {
      s = delta / (1.0 - abs(2.0 * l - 1.0))
    }

    var h: Double
    if delta == 0 {
      h = 0
    } else if maxC == r {
      h = 60.0 * (((g - b) / delta).truncatingRemainder(dividingBy: 6.0))
    } else if maxC == g {
      h = 60.0 * (((b - r) / delta) + 2.0)
    } else {
      h = 60.0 * (((r - g) / delta) + 4.0)
    }
    if h < 0 { h += 360.0 }
    var hueInt = Int(h.rounded())
    if hueInt >= 360 || hueInt < 0 { hueInt = ((hueInt % 360) + 360) % 360 }

    return HSLComponents(
      hue: hueInt,
      saturation: Int((s * 100.0).rounded()),
      lightness: Int((l * 100.0).rounded())
    )
  }

  /// CSS `hsl(H, S%, L%)` string (or `hsla(H, S%, L%, A)` when alpha < 1).
  public var hslString: String {
    let hsl = hslComponents
    if alpha8 < 255 {
      let a = (Double(alpha8) / 255.0 * 100.0).rounded() / 100.0
      return String(format: "hsla(%d, %d%%, %d%%, %.2g)", hsl.hue, hsl.saturation, hsl.lightness, a)
    }
    return "hsl(\(hsl.hue), \(hsl.saturation)%, \(hsl.lightness)%)"
  }

  public func formatted(as format: ColorFormat) -> String {
    switch format {
    case .hex: hex
    case .hexAlpha: hexWithAlpha
    case .rgb: rgbString
    case .hsl: hslString
    }
  }

  /// Returns this color composited over an opaque background color using standard source-over blending.
  public func composited(over background: ColorValue) -> ColorValue {
    let a = clamp(alpha)
    if a >= 1.0 { return ColorValue(red: red, green: green, blue: blue, alpha: 1.0) }
    let inv = 1.0 - a
    return ColorValue(
      red: red * a + background.red * inv,
      green: green * a + background.green * inv,
      blue: blue * a + background.blue * inv,
      alpha: 1.0
    )
  }

  /// WCAG 2.1 relative luminance for the opaque sRGB color (`0...1`).
  public var relativeLuminance: Double {
    let r = Self.linearize(Self.clampUnit(red))
    let g = Self.linearize(Self.clampUnit(green))
    let b = Self.linearize(Self.clampUnit(blue))
    return 0.2126 * r + 0.7152 * g + 0.0722 * b
  }

  /// WCAG 2.1 contrast ratio against `background` (`1.0...21.0`).
  ///
  /// When this color is translucent (`alpha < 1`), it is composited over `background` first.
  public func contrastRatio(against background: ColorValue) -> Double {
    let bg =
      background.alpha < 1.0
      ? background.composited(over: .black)
      : background
    let fg = alpha < 1.0 ? composited(over: bg) : self
    let l1 = max(fg.relativeLuminance, bg.relativeLuminance)
    let l2 = min(fg.relativeLuminance, bg.relativeLuminance)
    return (l1 + 0.05) / (l2 + 0.05)
  }

  private func clamp(_ value: Double) -> Double {
    Self.clampUnit(value)
  }

  private static func linearize(_ channel: Double) -> Double {
    channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
  }

  /// Inserts `color` at the front of `existing`, deduplicating by quantized `#RRGGBBAA`
  /// so minor floating-point drift from color space conversions never creates duplicates.
  public static func prependRecent(
    _ color: ColorValue,
    to existing: [ColorValue],
    limit: Int = maxRecentSwatches
  ) -> [ColorValue] {
    let sanitized = ColorValue(
      red8: color.red8, green8: color.green8, blue8: color.blue8, alpha8: color.alpha8)
    let targetKey = sanitized.hexWithAlpha
    var result: [ColorValue] = [sanitized]
    for item in existing {
      let normalized = ColorValue(
        red8: item.red8, green8: item.green8, blue8: item.blue8, alpha8: item.alpha8)
      if normalized.hexWithAlpha != targetKey && result.count < max(0, limit) {
        result.append(normalized)
      }
    }
    return limit <= 0 ? [] : Array(result.prefix(limit))
  }

  /// Sanitizes, deduplicates by quantized `#RRGGBBAA`, and caps persisted swatches.
  public static func sanitizeRecent(
    _ stored: [ColorValue],
    limit: Int = maxRecentSwatches
  ) -> [ColorValue] {
    guard limit > 0 else { return [] }
    var seen: Set<String> = []
    var result: [ColorValue] = []
    for item in stored {
      let normalized = ColorValue(
        red8: item.red8, green8: item.green8, blue8: item.blue8, alpha8: item.alpha8)
      if seen.insert(normalized.hexWithAlpha).inserted {
        result.append(normalized)
        if result.count == limit { break }
      }
    }
    return result
  }
}
