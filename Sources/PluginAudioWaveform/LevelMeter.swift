import Foundation

/// Turns audio into a scrolling row of bar heights between 0 and 1.
///
/// Each `push` collapses the samples of one frame of the interface into one bar: the RMS of the
/// samples, converted to decibels and mapped from `floor…0 dB` onto `0…1`. The new bar rises
/// quickly (attack) and falls slowly (release) relative to the previous one, so the row reads as
/// an envelope instead of flickering. No samples, or silence, give exactly 0: the meter never
/// invents a level.
struct LevelMeter: Equatable {
  static let defaultBarCount = 32
  /// Level at which a bar sits at zero height.
  static let floorDecibels: Float = -60
  /// Time constants of the smoothing, in seconds.
  static let attackTime: Float = 0.03
  static let releaseTime: Float = 0.2

  private(set) var levels: [Float]

  init(barCount: Int = defaultBarCount) {
    levels = Array(repeating: 0, count: max(1, barCount))
  }

  /// Clears every bar, as when a new session starts.
  mutating func reset() {
    levels = Array(repeating: 0, count: levels.count)
  }

  /// Appends the bar for `samples`, which were captured during the last `deltaTime` seconds.
  mutating func push(_ samples: [Float], deltaTime: TimeInterval) {
    let target = Self.level(of: samples)
    let previous = levels.last ?? 0
    let time = target > previous ? Self.attackTime : Self.releaseTime
    let coefficient = 1 - exp(-Float(max(0, deltaTime)) / time)
    var next = previous + (target - previous) * coefficient
    // Closes the exponential's tail: a bar that is audibly gone is exactly gone.
    if target == 0, next < 0.001 { next = 0 }
    levels.removeFirst()
    levels.append(min(1, max(0, next)))
  }

  /// The unsmoothed level of `samples`: 0 for none or for silence, 1 at full scale.
  static func level(of samples: [Float]) -> Float {
    guard !samples.isEmpty else { return 0 }
    var sum: Float = 0
    for sample in samples where sample.isFinite {
      sum += sample * sample
    }
    let rms = (sum / Float(samples.count)).squareRoot()
    guard rms > 0 else { return 0 }
    let decibels = 20 * log10(rms)
    return min(1, max(0, 1 - decibels / floorDecibels))
  }
}
