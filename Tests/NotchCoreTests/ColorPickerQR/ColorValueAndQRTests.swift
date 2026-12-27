import Foundation
import Testing

@testable import PluginColorPickerQR

@Suite("ColorPickerQR value formatting, WCAG contrast, and QR URL validation")
struct ColorPickerQRValueAndQRTests {
  @Test func formatsHexRGBAndHSL() {
    let red = ColorValue(red8: 255, green8: 0, blue8: 0)
    #expect(red.hex == "#FF0000")
    #expect(red.hexWithAlpha == "#FF0000FF")
    #expect(red.rgbString == "rgb(255, 0, 0)")
    #expect(red.hslString == "hsl(0, 100%, 50%)")

    let gray = ColorValue(red8: 128, green8: 128, blue8: 128)
    #expect(gray.hslComponents == HSLComponents(hue: 0, saturation: 0, lightness: 50))
    #expect(gray.hslString == "hsl(0, 0%, 50%)")

    let translucent = ColorValue(red8: 18, green8: 52, blue8: 86, alpha8: 128)
    #expect(translucent.hex == "#123456")
    #expect(translucent.hexWithAlpha == "#12345680")
    #expect(translucent.rgbString.hasPrefix("rgba(18, 52, 86,"))
    #expect(translucent.hslString.hasPrefix("hsla("))

    // Pure blue wraps cleanly to 240°
    let blue = ColorValue(red8: 0, green8: 0, blue8: 255)
    #expect(blue.hslComponents == HSLComponents(hue: 240, saturation: 100, lightness: 50))
  }

  @Test func handlesNaNInfinityAndOutOfRangeComponents() {
    let clamped = ColorValue(red: .nan, green: .infinity, blue: -.infinity, alpha: 2.5)
    #expect(clamped.red8 == 0)
    #expect(clamped.green8 == 255)
    #expect(clamped.blue8 == 0)
    #expect(clamped.alpha8 == 255)
    #expect(clamped.hex == "#00FF00")
  }

  @Test func wcagContrastRatiosAndGrades() {
    let bw = ColorValue.black.contrastRatio(against: .white)
    #expect(abs(bw - 21.0) < 0.01)
    #expect(WCAGGrade.grade(for: bw) == .aaa)

    let same = ColorValue.white.contrastRatio(against: .white)
    #expect(abs(same - 1.0) < 0.001)
    #expect(WCAGGrade.grade(for: same) == .fail)

    // Translucent black (50% alpha) over white composites to mid-gray (~#808080)
    let halfBlack = ColorValue(red: 0, green: 0, blue: 0, alpha: 0.5)
    let ratio = halfBlack.contrastRatio(against: .white)
    #expect(ratio > 3.5 && ratio < 4.5)
    #expect(WCAGGrade.grade(for: ratio) == .aaLarge)
  }

  @Test func recentSwatchesCapAndDeduplicateFloatDrift() {
    var list: [ColorValue] = []
    for i in 0..<15 {
      list = ColorValue.prependRecent(ColorValue(red8: i * 10, green8: 0, blue8: 0), to: list)
    }
    #expect(list.count == ColorValue.maxRecentSwatches)
    #expect(list.first?.red8 == 140)

    // Tiny float drift that rounds to the same byte should move to front without adding a duplicate.
    let drifted = ColorValue(red: 100.0 / 255.0 + 0.0001, green: 0, blue: 0, alpha: 1.0)
    let deduped = ColorValue.prependRecent(drifted, to: list)
    #expect(deduped.count == ColorValue.maxRecentSwatches)
    #expect(deduped.first?.red8 == 100)
  }

  @Test func strictQRURLValidation() {
    let validHTTP = try? ValidatedQRURL.validate("HTTP://Example.COM/path?a=1")
    #expect(validHTTP != nil)
    #expect(validHTTP?.url.scheme == "http")

    let validHTTPS = try? ValidatedQRURL.validate("https://www.example.com:8443/hello")
    #expect(validHTTPS?.displayHost == "example.com")

    let rejected: [String] = [
      "",
      "   ",
      "javascript:alert(1)",
      "file:///etc/passwd",
      "data:text/html,<script>alert(1)</script>",
      "ftp://example.com/file",
      "shortcuts://run-shortcut?name=Evil",
      "https://user:pass@example.com/",
      "http://@example.com/",
      "http://:pass@example.com/",
      "https://example.com\\evil",
      "https://example.com/\r\nHeader:x",
      "https://example.com/%0d%0aSet-Cookie:a=b",
      "https://example.com/%00",
      "https://example.com:0/",
      "https://example.com:70000/",
      "https://example.com/" + String(repeating: "a", count: ValidatedQRURL.maximumLength),
    ]
    for candidate in rejected {
      #expect(
        (try? ValidatedQRURL.validate(candidate)) == nil, "Expected rejection for \(candidate)")
      if case .safeURL = QRPayload.classify(candidate) {
        Issue.record("Disallowed QR URL must never classify as safeURL: \(candidate)")
      }
    }

    if case .plainText(let text) = QRPayload.classify("WIFI:T:WPA;S:Home;P:secret;;") {
      #expect(text == "WIFI:T:WPA;S:Home;P:secret;;")
    } else {
      Issue.record("Expected Wi-Fi payload to remain plainText")
    }
  }
}
