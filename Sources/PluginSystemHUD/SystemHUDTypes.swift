import Foundation

/// Hardware feedback channels supported by the System HUD plugin.
public enum SystemHUDChannel: String, CaseIterable, Hashable, Codable, Sendable, Identifiable {
  case volume
  case displayBrightness
  case keyboardBacklight

  public var id: Self { self }

  public var title: String {
    switch self {
    case .volume: L10n.string("Volume")
    case .displayBrightness: L10n.string("Brightness")
    case .keyboardBacklight: L10n.string("Keyboard")
    }
  }
}

/// Normalized state of a single HUD channel.
public struct ChannelState: Hashable, Sendable {
  public var level: Double {
    didSet { level = Self.clamp(level) }
  }
  public var isMuted: Bool
  public var isAvailable: Bool
  public var isWritable: Bool

  public init(
    level: Double,
    isMuted: Bool = false,
    isAvailable: Bool = true,
    isWritable: Bool = true
  ) {
    self.level = Self.clamp(level)
    self.isMuted = isMuted
    self.isAvailable = isAvailable
    self.isWritable = isWritable
  }

  public var effectiveLevel: Double { isMuted ? 0 : level }
  public var percentage: Int { Int((effectiveLevel * 100).rounded()) }
  public var stepIndex: Int { Int((effectiveLevel * 16).rounded()) }

  public static func unavailable() -> ChannelState {
    ChannelState(level: 0, isMuted: false, isAvailable: false, isWritable: false)
  }

  /// Clamps finite values to `0...1`; maps NaN and infinities to `0`.
  public static func clamp(_ value: Double) -> Double {
    guard value.isFinite else { return 0 }
    return min(1, max(0, value))
  }

  public func systemImage(for channel: SystemHUDChannel) -> String {
    switch channel {
    case .volume:
      if isMuted || level <= 0.001 {
        "speaker.slash.fill"
      } else if level < 0.34 {
        "speaker.wave.1.fill"
      } else if level < 0.67 {
        "speaker.wave.2.fill"
      } else {
        "speaker.wave.3.fill"
      }
    case .displayBrightness:
      level < 0.5 ? "sun.min.fill" : "sun.max.fill"
    case .keyboardBacklight:
      level <= 0.001 ? "light.min" : "light.max"
    }
  }
}

/// An event emitted by a `SystemHUDProvider` when a channel changes.
public struct SystemHUDReading: Hashable, Sendable {
  public var channel: SystemHUDChannel
  public var level: Double
  public var isMuted: Bool
  public var isAvailable: Bool
  public var isWritable: Bool

  public init(
    channel: SystemHUDChannel,
    level: Double,
    isMuted: Bool = false,
    isAvailable: Bool = true,
    isWritable: Bool = true
  ) {
    self.channel = channel
    self.level = level
    self.isMuted = isMuted
    self.isAvailable = isAvailable
    self.isWritable = isWritable
  }
}

/// Snapshot of the HUD overlay currently shown in the notch.
public struct ActiveOverlay: Hashable, Sendable {
  public var channel: SystemHUDChannel
  public var level: Double
  public var isMuted: Bool
  public var updatedAt: Date

  public init(channel: SystemHUDChannel, level: Double, isMuted: Bool, updatedAt: Date) {
    self.channel = channel
    self.level = level
    self.isMuted = isMuted
    self.updatedAt = updatedAt
  }
}

/// Pure normalization helpers for hardware readings.
public enum SystemHUDMath {
  /// Normalizes a raw integer/float backlight reading within `min...max` to `0...1`.
  public static func parseBacklightLevel(value: Double, min: Double, max: Double) -> Double? {
    guard value.isFinite, min.isFinite, max.isFinite, max > min else { return nil }
    return ChannelState.clamp((value - min) / (max - min))
  }
}
