import Foundation

/// Writes archives of empty files byte by byte, including ones that no honest tool would create.
public struct ZipBuilder {
  public struct Entry {
    public var name: [UInt8]
    public var mode: UInt16 = 0o100644
    public var flags: UInt16 = 0
    public var extra: [UInt8] = []
    public var comment: [UInt8] = []
    /// System that created the entry: 3 is Unix, 0 is MS-DOS.
    public var system = 3
    public var localName: [UInt8]?
    public var localFlags: UInt16?
    public var localExtra: [UInt8] = []

    public init(_ name: String, mode: UInt16 = 0o100644, flags: UInt16 = 0, extra: [UInt8] = []) {
      self.name = Array(name.utf8)
      self.mode = mode
      self.flags = flags
      self.extra = extra
    }
  }

  public static let symbolicLink: UInt16 = 0o120777

  /// Info-ZIP's extra field that overrides the regular name.
  public static func unicodeName(_ name: String) -> [UInt8] {
    let bytes = Array(name.utf8)
    return little(0x7075, 2) + little(bytes.count + 5, 2) + [1] + little(0, 4) + bytes
  }

  public static func archive(
    _ entries: [Entry],
    declaredCount: Int? = nil,
    gap: Int = 0,
    comment: [UInt8] = [],
    disk: Int = 0
  ) -> Data {
    var local: [UInt8] = []
    var central: [UInt8] = []
    for entry in entries {
      let offset = local.count
      let localName = entry.localName ?? entry.name
      let localFlags = entry.localFlags ?? entry.flags
      let localCommon =
        little(20, 2) + little(Int(localFlags), 2) + little(0, 18) + little(localName.count, 2)
      let centralCommon =
        little(20, 2) + little(Int(entry.flags), 2) + little(0, 18) + little(entry.name.count, 2)
      local +=
        little(0x0403_4b50, 4) + localCommon + little(entry.localExtra.count, 2) + localName
        + entry.localExtra
      central += little(0x0201_4b50, 4) + little(entry.system << 8 | 20, 2) + centralCommon
      central += little(entry.extra.count, 2) + little(entry.comment.count, 2) + little(0, 6)
      central += little(Int(entry.mode), 2) + little(offset, 4)
      central += entry.name + entry.extra + entry.comment
    }
    let count = declaredCount ?? entries.count
    let end =
      little(0x0605_4b50, 4) + little(disk, 2) + little(disk, 2) + little(count, 2)
      + little(count, 2) + little(central.count, 4) + little(local.count, 4)
      + little(comment.count, 2)
    return Data(local + central + [UInt8](repeating: 0, count: gap) + end + comment)
  }

  /// An archive from which `unzip` extracts `hidden`, although the comment of that entry holds a
  /// second directory with `decoy` and the ZIP64 records that lead to it.
  public static func archive(hiding hidden: Entry, behind decoy: Entry) -> Data {
    let decoyDirectory = archive([decoy]).dropFirst(30 + decoy.name.count).dropLast(22)
    let decoyStart = 30 + hidden.name.count + 46 + hidden.name.count + hidden.extra.count
    let end64 =
      little(0x0606_4b50, 4) + little(44, 8) + little(0, 12) + little(1, 8) + little(1, 8)
      + little(decoyDirectory.count, 8) + little(decoyStart, 8)
    let locator =
      little(0x0706_4b50, 4) + little(0, 4) + little(decoyStart + decoyDirectory.count, 8)
      + little(1, 4)
    var hidden = hidden
    hidden.comment = decoyDirectory + end64 + locator
    return archive([hidden])
  }

  /// A ZIP64 record that overlaps its own locator.
  public static func overlappingZip64Records() -> Data {
    let locator = little(0x0706_4b50, 4) + little(0, 12) + little(1, 4)
    let end = little(0x0605_4b50, 4) + little(0, 16) + little(40, 2)
    return Data(little(0x0606_4b50, 4) + locator + end + little(0, 40))
  }

  private static func little(_ value: Int, _ length: Int) -> [UInt8] {
    (0..<length).map { $0 < 8 ? UInt8(truncatingIfNeeded: value >> ($0 * 8)) : 0 }
  }
}
