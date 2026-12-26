/// The best USB speed each device model has been seen at, so a later slower link stands out.
///
/// Keyed by `idVendor:idProduct`, never by serial number: the same model has the same capability
/// and no identifier of a specific unit is stored. Ordered by recent use; the oldest entry is
/// dropped beyond `capacity`.
struct LinkBaselineStore: Hashable, Sendable {
  struct Entry: Hashable, Codable, Sendable {
    var key: String
    var name: String
    var bestSpeed: USBSpeed
  }

  static let capacity = 100

  /// Least recently used first.
  private(set) var entries: [Entry] = []

  init() {}

  init(entries: [Entry]) {
    for entry in entries {
      remove(entry.key)
      self.entries.append(entry)
    }
    trim()
  }

  func bestSpeed(for key: String) -> USBSpeed? {
    entries.first { $0.key == key }?.bestSpeed
  }

  /// Records a sighting. The baseline only ever rises here. Returns whether anything changed, so
  /// callers persist only when needed.
  @discardableResult
  mutating func learn(key: String, name: String, speed: USBSpeed) -> Bool {
    guard let index = entries.firstIndex(where: { $0.key == key }) else {
      entries.append(Entry(key: key, name: name, bestSpeed: speed))
      trim()
      return true
    }
    var entry = entries[index]
    let wasLast = index == entries.count - 1
    let isSame = entry.bestSpeed >= speed && entry.name == name
    entry.bestSpeed = max(entry.bestSpeed, speed)
    entry.name = name
    entries.remove(at: index)
    entries.append(entry)
    return !(wasLast && isSame)
  }

  /// "Accept this as normal": the user dismissed the alert, so the current speed becomes the
  /// baseline even though it is lower. Does nothing for a model that was never recorded.
  @discardableResult
  mutating func lower(key: String, to speed: USBSpeed) -> Bool {
    guard let index = entries.firstIndex(where: { $0.key == key }),
      entries[index].bestSpeed > speed
    else {
      return false
    }
    entries[index].bestSpeed = speed
    return true
  }

  private mutating func remove(_ key: String) {
    entries.removeAll { $0.key == key }
  }

  private mutating func trim() {
    if entries.count > Self.capacity {
      entries.removeFirst(entries.count - Self.capacity)
    }
  }
}

extension LinkBaselineStore: Codable {
  /// Encoded as a plain array of `{key, name, bestSpeed}`.
  func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(entries)
  }

  /// Skips entries that no longer decode (an unknown speed, a missing field) instead of
  /// discarding the whole store.
  init(from decoder: any Decoder) throws {
    var container = try decoder.unkeyedContainer()
    var decoded: [Entry] = []
    while !container.isAtEnd {
      if let entry = try? container.decode(Lossy<Entry>.self).value {
        decoded.append(entry)
      }
    }
    self.init(entries: decoded)
  }

  private struct Lossy<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: any Decoder) {
      value = try? Value(from: decoder)
    }
  }
}
