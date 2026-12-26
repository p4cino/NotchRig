import Foundation
import PluginMediaCore

#if canImport(CoreFoundation)
  import CoreFoundation
#endif

/// Normalized metadata payload emitted by `ungive/mediaremote-adapter`.
public struct MediaRemoteAdapterPayload: Equatable, Sendable {
  public var title: String?
  public var artist: String?
  public var album: String?
  public var duration: TimeInterval?
  public var elapsedTime: TimeInterval?
  public var playbackRate: Double?
  public var isPlaying: Bool?
  public var timestamp: Date?
  public var trackIdentifier: String?
  public var bundleIdentifier: String?
  public var artworkData: Data?

  public init(
    title: String? = nil,
    artist: String? = nil,
    album: String? = nil,
    duration: TimeInterval? = nil,
    elapsedTime: TimeInterval? = nil,
    playbackRate: Double? = nil,
    isPlaying: Bool? = nil,
    timestamp: Date? = nil,
    trackIdentifier: String? = nil,
    bundleIdentifier: String? = nil,
    artworkData: Data? = nil
  ) {
    self.title = title
    self.artist = artist
    self.album = album
    self.duration = duration
    self.elapsedTime = elapsedTime
    self.playbackRate = playbackRate
    self.isPlaying = isPlaying
    self.timestamp = timestamp
    self.trackIdentifier = trackIdentifier
    self.bundleIdentifier = bundleIdentifier
    self.artworkData = artworkData
  }
}

/// Outcome of decoding a single line from the adapter stream or `get` command.
public enum MediaRemoteAdapterDecodeResult: Equatable, Sendable {
  case empty
  case payload(MediaRemoteAdapterPayload)
  case malformed
}

/// Stateful NDJSON decoder for `mediaremote-adapter` `stream` and `get` JSON output.
public struct MediaRemoteAdapterStreamDecoder: Sendable {
  // Decoding runs on the main actor, so a line (artwork included) is kept small.
  public static let maximumLineBytes = 6 * 1024 * 1024
  public static let maximumArtworkBytes = 4 * 1024 * 1024
  public static let maximumEncodedArtworkCharacters = 5_600_000

  private var currentPayload = MediaRemoteAdapterPayload()

  public init() {}

  public mutating func reset() {
    currentPayload = MediaRemoteAdapterPayload()
  }

  public mutating func decodeLine(_ line: String) -> MediaRemoteAdapterDecodeResult {
    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return .empty }

    let utf8Data = Data(trimmed.utf8)
    guard utf8Data.count <= Self.maximumLineBytes else { return .malformed }

    guard let rawObject = try? JSONSerialization.jsonObject(with: utf8Data),
      let root = rawObject as? [String: Any]
    else {
      return .malformed
    }

    let payloadDictionary: [String: Any]
    let isDiff: Bool

    if root["type"] != nil || root["payload"] != nil {
      guard let type = root["type"] as? String, type == "data",
        let rawPayload = root["payload"]
      else {
        return .malformed
      }
      if rawPayload is NSNull {
        reset()
        return .empty
      }
      guard let dict = rawPayload as? [String: Any] else {
        return .malformed
      }
      payloadDictionary = dict
      isDiff = Self.boolValue(root["diff"]) ?? false
    } else {
      payloadDictionary = root
      isDiff = false
    }

    if payloadDictionary.isEmpty, !isDiff {
      reset()
      return .empty
    }

    var next = isDiff ? currentPayload : MediaRemoteAdapterPayload()
    apply(payloadDictionary, to: &next)

    let hasMeaningfulFields =
      !(next.title?.isEmpty ?? true)
      || next.isPlaying != nil
      || !(next.bundleIdentifier?.isEmpty ?? true)

    guard hasMeaningfulFields else {
      reset()
      return .empty
    }

    currentPayload = next
    return .payload(next)
  }

  public static func snapshot(
    from payload: MediaRemoteAdapterPayload,
    source: MediaSource.ID,
    fallbackNow: Date
  ) -> PlaybackSnapshot? {
    guard let title = payload.title, !title.isEmpty else { return nil }
    let isPlaying = payload.isPlaying ?? ((payload.playbackRate ?? 0) > 0)
    let rawRate = payload.playbackRate ?? 1
    let playbackRate = rawRate.isFinite && rawRate > 0 ? rawRate : 1
    let trackID = payload.trackIdentifier.flatMap { $0.isEmpty ? nil : "mra:\($0)" }
    let track = MediaTrack(
      id: trackID,
      title: title,
      artist: payload.artist ?? "",
      album: payload.album ?? "",
      duration: payload.duration
    )
    return PlaybackSnapshot(
      source: source,
      track: track,
      artwork: payload.artworkData.map(MediaArtwork.data),
      isPlaying: isPlaying,
      playbackRate: playbackRate,
      elapsed: payload.elapsedTime,
      at: payload.timestamp ?? fallbackNow
    )
  }

  private func apply(_ dict: [String: Any], to payload: inout MediaRemoteAdapterPayload) {
    if dict.keys.contains("title") {
      payload.title = Self.stringValue(dict["title"])
    }
    if dict.keys.contains("artist") {
      payload.artist = Self.stringValue(dict["artist"])
    }
    if dict.keys.contains("album") {
      payload.album = Self.stringValue(dict["album"])
    }

    let durationKeys = ["duration", "durationMicros"]
    if Self.containsAnyKey(in: dict, keys: durationKeys) {
      payload.duration = Self.nonNegativeSeconds(
        in: dict,
        candidates: [("duration", 1), ("durationMicros", 1_000_000)]
      )
    }

    let elapsedKeys = ["elapsedTime", "elapsedTimeMicros", "elapsedTimeNow"]
    if Self.containsAnyKey(in: dict, keys: elapsedKeys) {
      payload.elapsedTime = Self.nonNegativeSeconds(
        in: dict,
        candidates: [
          ("elapsedTime", 1),
          ("elapsedTimeMicros", 1_000_000),
          ("elapsedTimeNow", 1),
        ]
      )
    }

    if dict.keys.contains("playbackRate") {
      payload.playbackRate = Self.nonNegativeDouble(dict["playbackRate"])
    }
    if dict.keys.contains("playing") {
      payload.isPlaying = Self.boolValue(dict["playing"])
    }
    if dict.keys.contains("timestamp") {
      payload.timestamp = Self.parseTimestamp(dict["timestamp"])
    }

    let trackIDKeys = ["uniqueIdentifier", "contentItemIdentifier"]
    if Self.containsAnyKey(in: dict, keys: trackIDKeys) {
      payload.trackIdentifier =
        Self.identifierValue(dict["uniqueIdentifier"])
        ?? Self.identifierValue(dict["contentItemIdentifier"])
    }

    let bundleIDKeys = ["bundleIdentifier", "parentApplicationBundleIdentifier"]
    if Self.containsAnyKey(in: dict, keys: bundleIDKeys) {
      payload.bundleIdentifier =
        Self.stringValue(dict["bundleIdentifier"])
        ?? Self.stringValue(dict["parentApplicationBundleIdentifier"])
    }

    if dict.keys.contains("artworkData") {
      payload.artworkData = Self.decodeArtwork(dict["artworkData"])
    }
  }

  private static func containsAnyKey(in dict: [String: Any], keys: [String]) -> Bool {
    keys.contains { dict.keys.contains($0) }
  }

  private static func stringValue(_ raw: Any?) -> String? {
    guard let string = raw as? String, !string.isEmpty else { return nil }
    return string
  }

  private static func boolValue(_ raw: Any?) -> Bool? {
    guard let raw, !(raw is NSNull) else { return nil }
    #if canImport(CoreFoundation)
      if let number = raw as? NSNumber {
        guard CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
      }
      return nil
    #else
      return raw as? Bool
    #endif
  }

  private static func nonNegativeDouble(_ raw: Any?) -> Double? {
    guard let raw, !(raw is NSNull) else { return nil }
    #if canImport(CoreFoundation)
      guard let number = raw as? NSNumber,
        CFGetTypeID(number) != CFBooleanGetTypeID()
      else {
        return nil
      }
      let value = number.doubleValue
    #else
      guard !(raw is Bool), let value = raw as? Double else { return nil }
    #endif
    guard value.isFinite, value >= 0 else { return nil }
    return value
  }

  private static func nonNegativeSeconds(
    in dict: [String: Any],
    candidates: [(key: String, divisor: Double)]
  ) -> TimeInterval? {
    for candidate in candidates {
      if let value = nonNegativeDouble(dict[candidate.key]) {
        return value / candidate.divisor
      }
    }
    return nil
  }

  private static func identifierValue(_ raw: Any?) -> String? {
    guard let raw, !(raw is NSNull) else { return nil }
    if let string = raw as? String {
      return string.isEmpty ? nil : string
    }
    #if canImport(CoreFoundation)
      if let number = raw as? NSNumber {
        guard CFGetTypeID(number) != CFBooleanGetTypeID(), !CFNumberIsFloatType(number) else {
          return nil
        }
        return String(number.int64Value)
      }
    #else
      if let value = raw as? Int64 {
        return String(value)
      }
      if let value = raw as? Int {
        return String(value)
      }
    #endif
    return nil
  }

  private static func parseTimestamp(_ raw: Any?) -> Date? {
    guard let string = raw as? String, !string.isEmpty else { return nil }
    let fractionalFormatter = ISO8601DateFormatter()
    fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = fractionalFormatter.date(from: string) {
      return date
    }
    let standardFormatter = ISO8601DateFormatter()
    standardFormatter.formatOptions = [.withInternetDateTime]
    return standardFormatter.date(from: string)
  }

  private static func decodeArtwork(_ raw: Any?) -> Data? {
    guard let encoded = raw as? String,
      !encoded.isEmpty,
      encoded.count <= maximumEncodedArtworkCharacters,
      let decoded = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters),
      !decoded.isEmpty,
      decoded.count <= maximumArtworkBytes
    else {
      return nil
    }
    return decoded
  }
}
