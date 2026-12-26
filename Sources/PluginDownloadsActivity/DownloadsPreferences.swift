import Foundation

/// User-adjustable behaviour of the Downloads plugin.
struct DownloadsPreferences: Hashable, Codable, Sendable {
  static let displaySecondsRange = 3...60

  /// How long the "finished" Live Activity stays after a download ends.
  var finishedDisplaySeconds = 8 {
    didSet { finishedDisplaySeconds = Self.clamped(finishedDisplaySeconds) }
  }

  init() {}

  /// Tolerates missing, unknown and out-of-range values from persisted preferences.
  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let seconds = try? container.decodeIfPresent(Int.self, forKey: .finishedDisplaySeconds)
    finishedDisplaySeconds = Self.clamped(seconds ?? Self().finishedDisplaySeconds)
  }

  private static func clamped(_ value: Int) -> Int {
    min(max(value, displaySecondsRange.lowerBound), displaySecondsRange.upperBound)
  }
}
