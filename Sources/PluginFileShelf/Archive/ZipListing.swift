import Foundation

/// The entries an archive declares in its central directory.
///
/// Reading them directly, instead of parsing a tool's output, keeps the raw bytes of every name and
/// tells which entries are symbolic links. Anything ambiguous is rejected as malformed.
struct ZipListing {
  struct Entry: Equatable {
    let name: [UInt8]
    /// Alternative name from an Info-ZIP extra field, which `unzip` prefers over `name`.
    let unicodeName: [UInt8]?
    let isSymbolicLink: Bool
    /// Whether `unzip` converts the name from an old code page, so that the result is unknown here.
    let isNameAmbiguous: Bool
    let isEncrypted: Bool
  }

  let entries: [Entry]

  init(contentsOf archive: URL) throws {
    let file = try FileHandle(forReadingFrom: archive)
    defer { try? file.close() }
    let directory = try Self.centralDirectory(in: file)
    entries = try Self.parse(
      directory.bytes, in: file, directoryOffset: directory.offset, expectedCount: directory.count)
  }

  // MARK: Locating the central directory

  private enum Signature {
    static let localHeader: UInt64 = 0x0403_4b50
    static let entry: UInt64 = 0x0201_4b50
    static let end: UInt64 = 0x0605_4b50
    static let end64: UInt64 = 0x0606_4b50
    static let end64Locator: UInt64 = 0x0706_4b50
  }

  private static func centralDirectory(
    in file: FileHandle
  ) throws -> (bytes: ByteReader, offset: UInt64, count: UInt64) {
    let endLength = 22
    let fileSize = try file.seekToEnd()
    // The end record is followed only by a comment of at most 65,535 bytes.
    let tailLength = min(fileSize, UInt64(endLength) + 65_535)
    let tailStart = fileSize - tailLength
    let tail = try file.bytes(at: tailStart, count: tailLength)

    var position = tail.count - endLength
    while position >= 0, try tail.integer(at: position, length: 4) != Signature.end {
      position -= 1
    }
    guard
      position >= 0,
      try position + endLength + tail.int(at: position + 20, length: 2) == tail.count
    else { throw ArchiveError.malformed }

    let disk = try tail.integer(at: position + 4, length: 2)
    let directoryDisk = try tail.integer(at: position + 6, length: 2)
    let diskCount = try tail.integer(at: position + 8, length: 2)
    var count = try tail.integer(at: position + 10, length: 2)
    var size = try tail.integer(at: position + 12, length: 4)
    var offset = try tail.integer(at: position + 16, length: 4)
    var end = tailStart + UInt64(position)
    guard
      disk == 0 || disk == 0xFFFF,
      directoryDisk == 0 || directoryDisk == 0xFFFF,
      diskCount == count
    else { throw ArchiveError.malformed }

    let locatorLength: UInt64 = 20
    var hasZip64 = false
    if end >= locatorLength {
      let locator = try file.bytes(at: end - locatorLength, count: locatorLength)
      if try locator.integer(at: 0, length: 4) == Signature.end64Locator {
        let locatorStart = end - locatorLength
        let locatorDisk = try locator.integer(at: 4, length: 4)
        let totalDisks = try locator.integer(at: 16, length: 4)
        end = try locator.integer(at: 8, length: 8)
        let record = try file.bytes(at: end, count: 56)
        // The record must reach up to the locator. Its size field leaves out the first 12 bytes.
        guard
          locatorDisk == 0, totalDisks <= 1,
          try record.integer(at: 0, length: 4) == Signature.end64,
          locatorStart >= 56, end <= locatorStart - 56,
          try record.integer(at: 4, length: 8) == locatorStart - end - 12,
          try record.integer(at: 16, length: 4) == 0,
          try record.integer(at: 20, length: 4) == 0
        else { throw ArchiveError.malformed }
        let diskCount64 = try record.integer(at: 24, length: 8)
        let count64 = try record.integer(at: 32, length: 8)
        let size64 = try record.integer(at: 40, length: 8)
        let offset64 = try record.integer(at: 48, length: 8)
        // An entry's comment can pose as a locator. `unzip` ignores it unless a regular field is at
        // its maximum, so a contradiction means that it would read another directory than this one.
        guard
          diskCount64 == count64,
          count == count64 || count == 0xFFFF,
          size == size64 || size == 0xFFFF_FFFF,
          offset == offset64 || offset == 0xFFFF_FFFF
        else { throw ArchiveError.malformed }
        (count, size, offset) = (count64, size64, offset64)
        hasZip64 = true
      }
    }
    if !hasZip64 {
      guard
        disk == 0, directoryDisk == 0,
        count != 0xFFFF, size != 0xFFFF_FFFF, offset != 0xFFFF_FFFF
      else {
        throw ArchiveError.malformed
      }
    }

    // The directory must fill the space up to the end record. A gap could hide a second directory.
    guard size <= end, offset == end - size else { throw ArchiveError.malformed }
    return (try file.bytes(at: offset, count: size), offset, count)
  }

  // MARK: Parsing entries

  private static func parse(
    _ bytes: ByteReader,
    in file: FileHandle,
    directoryOffset: UInt64,
    expectedCount: UInt64
  ) throws -> [Entry] {
    var entries: [Entry] = []
    var position = 0
    while position < bytes.count {
      guard try bytes.integer(at: position, length: 4) == Signature.entry else {
        throw ArchiveError.malformed
      }
      let nameStart = position + 46
      let extraStart = try nameStart + bytes.int(at: position + 28, length: 2)
      let commentStart = try extraStart + bytes.int(at: position + 30, length: 2)
      let system = try bytes.integer(at: position + 5, length: 1)
      let flags = try bytes.integer(at: position + 8, length: 2)
      let fileMode = try bytes.integer(at: position + 40, length: 2)
      let name = try bytes.slice(nameStart..<extraStart)
      let extra = try ByteReader(bytes.slice(extraStart..<commentStart))
      let centralUnicodeName = try unicodeName(in: extra)
      let localOffset = try localHeaderOffset(in: bytes, at: position, extra: extra)
      let local = try readLocalHeader(
        in: file, at: localOffset, limit: directoryOffset, expectedName: name)
      if let centralUnicodeName, let localUnicodeName = local.unicodeName,
        centralUnicodeName != localUnicodeName
      {
        throw ArchiveError.malformed
      }
      let isFromUnix = system == 3 || system == 19
      let isMarkedAsUTF8 = (flags & 0x800 != 0) && (local.flags & 0x800 != 0)
      entries.append(
        Entry(
          name: name,
          unicodeName: centralUnicodeName ?? local.unicodeName,
          isSymbolicLink: fileMode & 0o170000 == 0o120000,
          isNameAmbiguous: !isFromUnix && !isMarkedAsUTF8 && name.contains { $0 >= 0x80 },
          isEncrypted: (flags | local.flags) & 1 != 0
        ))
      position = try commentStart + bytes.int(at: position + 32, length: 2)
    }
    guard position == bytes.count, UInt64(entries.count) == expectedCount else {
      throw ArchiveError.malformed
    }
    return entries
  }

  /// Verifies that the local file header agrees with the central directory, so tools that prefer
  /// local headers cannot extract a different name or ignore encryption.
  private static func readLocalHeader(
    in file: FileHandle,
    at offset: UInt64,
    limit: UInt64,
    expectedName: [UInt8]
  ) throws -> (flags: UInt64, unicodeName: [UInt8]?) {
    let fixedLength: UInt64 = 30
    guard offset <= limit, fixedLength <= limit - offset else { throw ArchiveError.malformed }
    let header = try file.bytes(at: offset, count: fixedLength)
    guard try header.integer(at: 0, length: 4) == Signature.localHeader else {
      throw ArchiveError.malformed
    }
    let flags = try header.integer(at: 6, length: 2)
    let nameLength = try header.integer(at: 26, length: 2)
    let extraLength = try header.integer(at: 28, length: 2)
    let variableLength = nameLength + extraLength
    guard variableLength <= limit - offset - fixedLength else { throw ArchiveError.malformed }
    let variable = try file.bytes(at: offset + fixedLength, count: variableLength)
    let nameEnd = Int(nameLength)
    guard try variable.slice(0..<nameEnd) == expectedName else { throw ArchiveError.malformed }
    let extra = try ByteReader(variable.slice(nameEnd..<variable.count))
    return (flags, try unicodeName(in: extra))
  }

  private static func localHeaderOffset(
    in bytes: ByteReader,
    at position: Int,
    extra: ByteReader
  ) throws -> UInt64 {
    let offset = try bytes.integer(at: position + 42, length: 4)
    guard offset == 0xFFFF_FFFF else { return offset }
    var skip = 0
    if try bytes.integer(at: position + 24, length: 4) == 0xFFFF_FFFF { skip += 8 }
    if try bytes.integer(at: position + 20, length: 4) == 0xFFFF_FFFF { skip += 8 }
    guard let zip64 = try extraField(0x0001, in: extra) else { throw ArchiveError.malformed }
    return try zip64.integer(at: skip, length: 8)
  }

  private static func extraField(_ tag: UInt64, in extra: ByteReader) throws -> ByteReader? {
    let headerLength = 4
    var position = 0
    while position + headerLength <= extra.count {
      let start = position + headerLength
      let end = try start + extra.int(at: position + 2, length: 2)
      guard end <= extra.count else { throw ArchiveError.malformed }
      if try extra.integer(at: position, length: 2) == tag {
        return try ByteReader(extra.slice(start..<end))
      }
      position = end
    }
    return nil
  }

  private static func unicodeName(in extra: ByteReader) throws -> [UInt8]? {
    let headerLength = 4
    var position = 0
    var name: [UInt8]?
    while position + headerLength <= extra.count {
      let start = position + headerLength
      let end = try start + extra.int(at: position + 2, length: 2)
      guard end <= extra.count else { throw ArchiveError.malformed }
      if try extra.integer(at: position, length: 2) == 0x7075 {
        // With several of these, which one counts is up to the tool.
        guard name == nil, end >= start + 5 else { throw ArchiveError.malformed }
        // A version byte and a checksum of the regular name precede the alternative one.
        name = try extra.slice(start + 5..<end)
      }
      position = end
    }
    return name
  }
}

/// Bounds-checked access to little-endian data from an untrusted file.
private struct ByteReader {
  private let bytes: [UInt8]

  init(_ bytes: [UInt8]) {
    self.bytes = bytes
  }

  var count: Int { bytes.count }

  func slice(_ range: Range<Int>) throws -> [UInt8] {
    guard range.lowerBound >= 0, range.upperBound <= bytes.count else {
      throw ArchiveError.malformed
    }
    return Array(bytes[range])
  }

  func integer(at offset: Int, length: Int) throws -> UInt64 {
    guard offset >= 0, offset + length <= bytes.count else { throw ArchiveError.malformed }
    return bytes[offset..<offset + length].reversed().reduce(0) { $0 << 8 | UInt64($1) }
  }

  /// For fields of at most four bytes, which always fit.
  func int(at offset: Int, length: Int) throws -> Int {
    Int(try integer(at: offset, length: length))
  }
}

extension FileHandle {
  /// Reads exactly `count` bytes, or throws if the file is shorter.
  fileprivate func bytes(at offset: UInt64, count: UInt64) throws -> ByteReader {
    let size = try seekToEnd()
    guard offset <= size, count <= size - offset else { throw ArchiveError.malformed }
    guard count > 0 else { return ByteReader([]) }
    try seek(toOffset: offset)
    guard let data = try read(upToCount: Int(count)), data.count == Int(count) else {
      throw ArchiveError.malformed
    }
    return ByteReader(Array(data))
  }
}
