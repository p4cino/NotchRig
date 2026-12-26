import Foundation

/// Decodes binary data as `osascript` prints it, for example `«data tdtaFFD8FF»`.
enum AppleScriptData {
  static func decode(_ literal: String) -> Data? {
    let prefix = "«data "
    let typeCodeLength = 4
    guard literal.hasPrefix(prefix), literal.hasSuffix("»") else { return nil }
    let digits = literal.dropFirst(prefix.count + typeCodeLength).dropLast().utf8
    guard !digits.isEmpty, digits.count.isMultiple(of: 2) else { return nil }

    var data = Data(capacity: digits.count / 2)
    var high: UInt8?
    for digit in digits {
      guard let value = hexValue(digit) else { return nil }
      if let first = high {
        data.append(first << 4 | value)
        high = nil
      } else {
        high = value
      }
    }
    return data
  }

  private static func hexValue(_ digit: UInt8) -> UInt8? {
    switch digit {
    case UInt8(ascii: "0")...UInt8(ascii: "9"): digit - UInt8(ascii: "0")
    case UInt8(ascii: "A")...UInt8(ascii: "F"): digit - UInt8(ascii: "A") + 10
    case UInt8(ascii: "a")...UInt8(ascii: "f"): digit - UInt8(ascii: "a") + 10
    default: nil
    }
  }
}
