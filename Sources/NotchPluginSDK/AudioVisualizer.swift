import Synchronization

/// Describes a compact, host-rendered multi-bar audio visualizer.
public struct AudioVisualizerSpec: Hashable, Sendable {
  /// Minimum bar count accepted by the host visualizer renderer.
  public static let minBarCount = 3
  /// Maximum bar count accepted by the host visualizer renderer.
  public static let maxBarCount = 8
  /// Default bar count for compact notch visualizers.
  public static let defaultBarCount = 5

  /// Level source driving the visualizer bars.
  public enum Source: Hashable, Sendable {
    /// Pulls real levels from an in-process lock-free channel registered on `PluginContext`.
    case live(channelKey: String)
    /// Render-server-only decorative pulse driven solely by playback state (not real audio levels).
    case decorative
  }

  /// Level source driving the bars.
  public let source: Source
  /// Number of bars to display, clamped to `3...8`.
  public let barCount: Int

  /// Creates a visualizer specification with `barCount` clamped to `3...8`.
  public init(source: Source, barCount: Int = defaultBarCount) {
    self.source = source
    self.barCount = min(max(barCount, Self.minBarCount), Self.maxBarCount)
  }
}

/// Fixed-capacity lock-free sink for normalized visualizer bar levels (`0.0...1.0`).
///
/// Writers (for example, a background audio consumer draining a sample ring) and the host's
/// Core Animation renderer never contend on a lock and never call `publish()`.
public final class AudioLevelSink: Sendable {
  /// Maximum number of bar slots supported by a sink.
  public static let maxBars = AudioVisualizerSpec.maxBarCount

  private let bars: InlineArray<8, Atomic<UInt32>>

  /// Creates a zero-initialized lock-free level sink.
  public init() {
    bars = InlineArray { _ in Atomic<UInt32>(0) }
  }

  /// Stores a normalized bar level clamped to `0.0...1.0`. Non-finite values become `0`.
  public func store(bar index: Int, level: Float) {
    guard index >= 0, index < Self.maxBars else { return }
    let clamped = level.isFinite ? min(1, max(0, level)) : 0
    // Normalize -0.0 to +0.0 for deterministic bit patterns.
    let normalized: Float = clamped == 0 ? 0 : clamped
    bars[index].store(normalized.bitPattern, ordering: .relaxed)
  }

  /// Loads the latest normalized level for `index`, or `0` when out of bounds.
  public func load(bar index: Int) -> Float {
    guard index >= 0, index < Self.maxBars else { return 0 }
    return Float(bitPattern: bars[index].load(ordering: .relaxed))
  }

  /// Resets every bar level to `0`.
  public func clear() {
    for index in 0..<Self.maxBars {
      bars[index].store(0, ordering: .relaxed)
    }
  }
}
