import Foundation
import Testing

@testable import PluginAIQuota

@Suite("ProtobufWire")
struct ProtobufWireTests {
  private func fields(_ bytes: [UInt8]) throws -> [ProtobufField] {
    try ProtobufWireReader.fields(of: bytes[...])
  }

  @Test func readsEveryWireType() throws {
    var bytes = AIUsageProto.field(1, varint: 300)
    bytes += [0x11] + [1, 0, 0, 0, 0, 0, 0, 0]  // field 2, fixed64 = 1
    bytes += AIUsageProto.field(3, string: "hi")
    bytes += [0x25] + [2, 0, 0, 0]  // field 4, fixed32 = 2
    let parsed = try fields(bytes)

    #expect(parsed.map(\.number) == [1, 2, 3, 4])
    #expect(parsed[0].value == .varint(300))
    #expect(parsed[1].value == .fixed64(1))
    #expect(parsed[2].value == .lengthDelimited(Array("hi".utf8)[...]))
    #expect(parsed[3].value == .fixed32(2))
  }

  @Test func anEmptyBufferHasNoFields() throws {
    #expect(try fields([]).isEmpty)
  }

  @Test func readsAMaximalVarint() throws {
    let bytes = AIUsageProto.field(1, varint: UInt64.max)
    #expect(try fields(bytes).first?.value == .varint(UInt64.max))
  }

  @Test func nestedMessagesAreParsedOnRequest() throws {
    let inner = AIUsageProto.field(1, varint: 7) + AIUsageProto.field(2, string: "x")
    let message = try ProtobufMessage(AIUsageProto.field(5, bytes: inner))

    #expect(message.message(5)?.varint(1) == 7)
    #expect(message.message(5)?.string(2) == "x")
    #expect(message.message(6) == nil)
    #expect(message.varint(5) == nil)  // a field of another type is not a number
  }

  @Test func theLastValueOfARepeatedScalarWins() throws {
    let message = try ProtobufMessage(
      AIUsageProto.field(1, varint: 1) + AIUsageProto.field(1, varint: 2))
    #expect(message.varint(1) == 2)
  }

  @Test func unknownFieldsAreIgnoredByTheTypedLookups() throws {
    let message = try ProtobufMessage(
      AIUsageProto.field(900, varint: 1) + AIUsageProto.field(1, varint: 5)
        + AIUsageProto.field(77, string: "later field"))
    #expect(message.varint(1) == 5)
    #expect(message.fields.count == 3)
  }

  @Test func aTruncatedVarintThrows() {
    #expect(throws: ProtobufWireError.truncated) { try fields([0x08, 0x80]) }
    #expect(throws: ProtobufWireError.truncated) { try fields([0x80]) }
  }

  @Test func aTruncatedLengthDelimitedValueThrows() {
    #expect(throws: ProtobufWireError.lengthOutOfRange) { try fields([0x0A, 0x05, 0x01, 0x02]) }
  }

  @Test func aTruncatedFixedValueThrows() {
    #expect(throws: ProtobufWireError.truncated) { try fields([0x0D, 1, 2, 3]) }
    #expect(throws: ProtobufWireError.truncated) { try fields([0x09, 1, 2, 3, 4, 5, 6, 7]) }
  }

  @Test func aHugeLengthIsRefusedWithoutAllocating() {
    let huge = [0x0A] + AIUsageProto.varint(UInt64.max) + [0x01]
    #expect(throws: ProtobufWireError.lengthOutOfRange) { try fields(huge) }
    let big = [0x0A] + AIUsageProto.varint(UInt64(Int.max)) + [0x01]
    #expect(throws: ProtobufWireError.lengthOutOfRange) { try fields(big) }
    let justOver: [UInt8] = [0x0A, 0x03, 0x01, 0x02]
    #expect(throws: ProtobufWireError.lengthOutOfRange) { try fields(justOver) }
  }

  @Test func anOverlongVarintThrows() {
    let eleven = [UInt8](repeating: 0xFF, count: 10) + [0x01]
    #expect(throws: ProtobufWireError.malformedVarint) { try fields([0x08] + eleven) }
    // Ten bytes, but the last one carries more than the one bit that is left.
    let overflow = [UInt8](repeating: 0xFF, count: 9) + [0x02]
    #expect(throws: ProtobufWireError.malformedVarint) { try fields([0x08] + overflow) }
  }

  @Test func fieldNumberZeroIsInvalid() {
    #expect(throws: ProtobufWireError.invalidFieldNumber) { try fields([0x00, 0x01]) }
  }

  @Test func aFieldNumberAboveTheLimitIsInvalid() {
    let tag = AIUsageProto.varint(UInt64(0x2000_0000) << 3)
    #expect(throws: ProtobufWireError.invalidFieldNumber) { try fields(tag + [0x01]) }
  }

  @Test(arguments: [3, 4, 6, 7])
  func groupsAndReservedWireTypesAreRefused(wireType: Int) {
    #expect(throws: ProtobufWireError.unsupportedWireType(wireType)) {
      try fields([UInt8(8 | wireType), 0x01])
    }
  }

  @Test func tooManyFieldsThrow() {
    let bytes: [UInt8] = (0...ProtobufWireReader.maximumFields).flatMap { _ in [0x08, 0x01] }
    #expect(throws: ProtobufWireError.tooManyFields) { try fields(bytes) }
  }

  @Test func garbageNeverCrashes() {
    var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
    for _ in 0..<500 {
      var bytes: [UInt8] = []
      for _ in 0..<64 {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        bytes.append(UInt8(truncatingIfNeeded: seed >> 33))
      }
      _ = try? ProtobufMessage(bytes)
    }
  }

  @Test func aStringThatIsNotUTF8OrTooLongIsAbsent() throws {
    let invalid = try ProtobufMessage(AIUsageProto.field(1, bytes: [0xFF, 0xFE]))
    #expect(invalid.string(1) == nil)
    let long = try ProtobufMessage(
      AIUsageProto.field(1, string: String(repeating: "a", count: 300)))
    #expect(long.string(1) == nil)
    #expect(long.string(1, maximumBytes: 400)?.count == 300)
  }

  @Test func aMalformedNestedMessageIsLeftOut() throws {
    let message = try ProtobufMessage(
      AIUsageProto.field(1, bytes: [0x0A, 0x09])
        + AIUsageProto.field(1, bytes: AIUsageProto.field(1, varint: 4)))
    #expect(message.messages(1).count == 1)
  }
}
