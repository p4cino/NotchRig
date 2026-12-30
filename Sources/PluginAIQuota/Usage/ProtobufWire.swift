/// Why a buffer is not a well-formed protobuf message.
enum ProtobufWireError: Error, Equatable {
  case truncated
  case malformedVarint
  case invalidFieldNumber
  /// Groups (wire types 3 and 4) and the reserved types 6 and 7. A group cannot be skipped without
  /// parsing it, and nothing this plugin reads uses one.
  case unsupportedWireType(Int)
  case lengthOutOfRange
  case tooManyFields
}

/// The value of one field. A length-delimited value is a slice of the buffer, never a copy.
enum ProtobufWireValue: Equatable, Sendable {
  case varint(UInt64)
  case fixed64(UInt64)
  case fixed32(UInt32)
  case lengthDelimited(ArraySlice<UInt8>)
}

struct ProtobufField: Equatable, Sendable {
  let number: Int
  let value: ProtobufWireValue
}

/// A hand-written reader of the protobuf wire format, for blobs that other apps wrote.
///
/// The input is untrusted. Every length is checked against what is left in the buffer before it is
/// used, a varint is at most ten bytes, the number of fields is capped, and nothing here recurses:
/// the caller decides how deep to look. Unknown field numbers are simply returned, so a newer
/// writer that adds fields does not break a reader that ignores them.
struct ProtobufWireReader {
  /// More fields than this in one message is not a message that this plugin knows.
  static let maximumFields = 20_000

  private let bytes: ArraySlice<UInt8>
  private var position: Int

  init(_ bytes: ArraySlice<UInt8>) {
    self.bytes = bytes
    position = bytes.startIndex
  }

  init(_ bytes: [UInt8]) { self.init(bytes[...]) }

  /// The next field, or `nil` at the end of the buffer. Throws on anything malformed.
  mutating func next() throws -> ProtobufField? {
    guard position < bytes.endIndex else { return nil }
    let tag = try readVarint()
    let wireType = Int(tag & 7)
    let number = tag >> 3
    guard number >= 1, number <= 0x1FFF_FFFF else { throw ProtobufWireError.invalidFieldNumber }
    switch wireType {
    case 0:
      return ProtobufField(number: Int(number), value: .varint(try readVarint()))
    case 1:
      return ProtobufField(number: Int(number), value: .fixed64(try readFixed(byteCount: 8)))
    case 2:
      let length = try readVarint()
      let remaining = bytes.endIndex - position
      guard length <= UInt64(remaining) else { throw ProtobufWireError.lengthOutOfRange }
      let end = position + Int(length)
      defer { position = end }
      return ProtobufField(number: Int(number), value: .lengthDelimited(bytes[position..<end]))
    case 5:
      let raw = try readFixed(byteCount: 4)
      return ProtobufField(number: Int(number), value: .fixed32(UInt32(truncatingIfNeeded: raw)))
    default:
      throw ProtobufWireError.unsupportedWireType(wireType)
    }
  }

  /// Every field of `bytes`, in order. Throws if any part is malformed.
  static func fields(of bytes: ArraySlice<UInt8>) throws -> [ProtobufField] {
    var reader = ProtobufWireReader(bytes)
    var fields: [ProtobufField] = []
    while let field = try reader.next() {
      guard fields.count < maximumFields else { throw ProtobufWireError.tooManyFields }
      fields.append(field)
    }
    return fields
  }

  private mutating func readVarint() throws -> UInt64 {
    var result: UInt64 = 0
    var shift: UInt64 = 0
    for index in 0..<10 {
      guard position < bytes.endIndex else { throw ProtobufWireError.truncated }
      let byte = bytes[position]
      position += 1
      // The tenth byte may only carry the last bit of a 64-bit value.
      if index == 9, byte > 1 { throw ProtobufWireError.malformedVarint }
      result |= UInt64(byte & 0x7F) << shift
      if byte & 0x80 == 0 { return result }
      shift += 7
    }
    throw ProtobufWireError.malformedVarint
  }

  private mutating func readFixed(byteCount: Int) throws -> UInt64 {
    guard bytes.endIndex - position >= byteCount else { throw ProtobufWireError.truncated }
    var result: UInt64 = 0
    for offset in 0..<byteCount {
      result |= UInt64(bytes[position + offset]) << UInt64(8 * offset)
    }
    position += byteCount
    return result
  }
}

/// One parsed message: its fields, with typed lookups. A nested message is parsed on request, so
/// the depth that is read is always the depth the caller asked for.
struct ProtobufMessage: Sendable {
  let fields: [ProtobufField]

  init(_ bytes: ArraySlice<UInt8>) throws {
    fields = try ProtobufWireReader.fields(of: bytes)
  }

  init(_ bytes: [UInt8]) throws { try self.init(bytes[...]) }

  /// The last value of a varint field, as protobuf says for a repeated scalar.
  func varint(_ number: Int) -> UInt64? {
    for field in fields.reversed() where field.number == number {
      if case .varint(let value) = field.value { return value }
    }
    return nil
  }

  func bytes(_ number: Int) -> ArraySlice<UInt8>? {
    for field in fields where field.number == number {
      if case .lengthDelimited(let value) = field.value { return value }
    }
    return nil
  }

  /// A text field, or `nil` when it is absent, longer than `maximumBytes`, or not UTF-8.
  func string(_ number: Int, maximumBytes: Int = 256) -> String? {
    guard let bytes = bytes(number), bytes.count <= maximumBytes else { return nil }
    return String(validating: bytes, as: UTF8.self)
  }

  /// The first nested message of that number, or `nil` when it is absent or malformed.
  func message(_ number: Int) -> ProtobufMessage? {
    bytes(number).flatMap { try? ProtobufMessage($0) }
  }

  /// Every nested message of that number. A malformed one is left out.
  func messages(_ number: Int) -> [ProtobufMessage] {
    fields.compactMap { field in
      guard field.number == number, case .lengthDelimited(let bytes) = field.value else {
        return nil
      }
      return try? ProtobufMessage(bytes)
    }
  }
}
