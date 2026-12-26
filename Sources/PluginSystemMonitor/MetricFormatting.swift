import Foundation

/// Text for the numbers the views show. Pure and locale independent, so it is table tested.
enum MetricFormatting {
  /// "12 KB", "3.4 MB", "25.4 GB": decimal units like Activity Monitor, one decimal below 10.
  static func bytes(_ count: Double) -> String {
    let units = ["B", "KB", "MB", "GB", "TB"]
    var value = max(0, count)
    var index = 0
    while value >= 999.5, index < units.count - 1 {
      value /= 1000
      index += 1
    }
    let text =
      value < 9.95 && index > 0 ? String(format: "%.1f", value) : String(format: "%.0f", value)
    return "\(text) \(units[index])"
  }

  static func bytesPerSecond(_ rate: Double) -> String {
    "\(bytes(rate))/s"
  }

  static func percent(_ value: Double) -> String {
    "\(Int(min(100, max(0, value)).rounded()))%"
  }

  /// "45 s", "2 min", "1 h 30 min".
  static func duration(seconds: Int) -> String {
    if seconds < 60 { return "\(seconds) s" }
    let minutes = seconds / 60
    if minutes < 60 {
      return seconds % 60 == 0 ? "\(minutes) min" : "\(minutes) min \(seconds % 60) s"
    }
    let remainder = minutes % 60
    return remainder == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(remainder) min"
  }
}
