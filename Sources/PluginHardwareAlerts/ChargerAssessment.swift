/// Whether a charger reading looks like "the load exceeds what the charger delivers".
///
/// An adapter is connected and the battery is nevertheless supplying power. That is arithmetic,
/// not a judgement about the charger, so there is no table of wattages per Mac.
enum ChargerAssessment: Hashable, Sendable {
  struct Detail: Hashable, Sendable {
    var ratedWatts: Int
    /// Positive: how much the battery supplies.
    var drainWatts: Double
  }

  /// No adapter is connected.
  case noAdapter
  /// An adapter is connected and nothing is wrong, or the reading cannot say yet.
  case ok
  /// Worth confirming over time; one reading is never enough to alert.
  case candidate(Detail)

  /// The battery must supply at least this much, or this fraction of the rated power.
  static let minimumDrainWatts = 5.0
  static let minimumDrainFraction = 0.10
  /// When the adapter's measured input is below this fraction of its rating, the adapter is
  /// not the limit (macOS chose to discharge), so the reading is not a candidate.
  static let minimumInputFraction = 0.60

  init(_ reading: ChargerReading) {
    guard reading.isExternalConnected else {
      self = .noAdapter
      return
    }
    // Rated power is 0 or absent while the adapter is still negotiating: unknown, re-read later.
    guard let rated = reading.ratedWatts, rated > 0,
      !reading.isFullyCharged,
      let batteryPower = reading.batteryPowerWatts, batteryPower < 0
    else {
      self = .ok
      return
    }
    let ratedWatts = Double(rated)
    let drain = -batteryPower
    guard drain >= max(Self.minimumDrainWatts, Self.minimumDrainFraction * ratedWatts) else {
      self = .ok
      return
    }
    if let input = reading.systemPowerInWatts, input < Self.minimumInputFraction * ratedWatts {
      self = .ok
      return
    }
    self = .candidate(Detail(ratedWatts: rated, drainWatts: drain))
  }
}
