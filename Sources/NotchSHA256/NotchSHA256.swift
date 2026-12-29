import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif

/// Errors thrown while streaming SHA-256 digests from files or POSIX file descriptors.
public enum NotchSHA256Error: Error, Equatable, Sendable {
  case unreadableFile(String)
  case fileTooLarge(Int64)
  case cancelled
}

/// Incremental, zero-dependency, pure-Swift FIPS 180-4 SHA-256 hasher.
///
/// Safe and identical across macOS and Linux with no `CryptoKit` or `CommonCrypto` dependency.
public struct NotchSHA256Hasher: Sendable {
  private static let initialState:
    (
      UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32
    ) = (
      0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a,
      0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19
    )

  private static let roundConstants: [UInt32] = [
    0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5,
    0x3956_c25b, 0x59f1_11f1, 0x923f_82a4, 0xab1c_5ed5,
    0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3,
    0x72be_5d74, 0x80de_b1fe, 0x9bdc_06a7, 0xc19b_f174,
    0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc,
    0x2de9_2c6f, 0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da,
    0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7,
    0xc6e0_0bf3, 0xd5a7_9147, 0x06ca_6351, 0x1429_2967,
    0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc, 0x5338_0d13,
    0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85,
    0xa2bf_e8a1, 0xa81a_664b, 0xc24b_8b70, 0xc76c_51a3,
    0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070,
    0x19a4_c116, 0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5,
    0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f, 0x682e_6ff3,
    0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208,
    0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7, 0xc671_78f2,
  ]

  private var state = Self.initialState
  private var buffer: [UInt8] = []
  private var totalLength: UInt64 = 0

  public init() {
    buffer.reserveCapacity(64)
  }

  public mutating func update(_ bytes: UnsafeRawBufferPointer) {
    guard let base = bytes.baseAddress, !bytes.isEmpty else { return }
    totalLength &+= UInt64(bytes.count)

    var offset = 0
    if !buffer.isEmpty {
      let needed = 64 - buffer.count
      if bytes.count < needed {
        buffer.append(contentsOf: bytes)
        return
      }
      buffer.append(contentsOf: UnsafeRawBufferPointer(start: base, count: needed))
      buffer.withUnsafeBytes { block in
        Self.compress(block: block, state: &state)
      }
      buffer.removeAll(keepingCapacity: true)
      offset = needed
    }

    while bytes.count - offset >= 64 {
      let block = UnsafeRawBufferPointer(start: base.advanced(by: offset), count: 64)
      Self.compress(block: block, state: &state)
      offset += 64
    }

    if offset < bytes.count {
      buffer.append(
        contentsOf: UnsafeRawBufferPointer(
          start: base.advanced(by: offset),
          count: bytes.count - offset
        )
      )
    }
  }

  public mutating func update(_ data: Data) {
    data.withUnsafeBytes { update($0) }
  }

  public mutating func update(_ bytes: [UInt8]) {
    bytes.withUnsafeBytes { update($0) }
  }

  public mutating func finalize() -> [UInt8] {
    var localState = state
    var tail = buffer
    let bitLength = totalLength &* 8

    tail.append(0x80)
    let remainder = tail.count % 64
    let zeroPaddingCount = remainder <= 56 ? (56 - remainder) : (120 - remainder)
    if zeroPaddingCount > 0 {
      tail.append(contentsOf: repeatElement(UInt8(0), count: zeroPaddingCount))
    }
    for shift in stride(from: 56, through: 0, by: -8) {
      tail.append(UInt8(truncatingIfNeeded: bitLength >> shift))
    }

    tail.withUnsafeBytes { raw in
      guard let base = raw.baseAddress else { return }
      var offset = 0
      while offset < raw.count {
        let block = UnsafeRawBufferPointer(start: base.advanced(by: offset), count: 64)
        Self.compress(block: block, state: &localState)
        offset += 64
      }
    }

    var digest: [UInt8] = []
    digest.reserveCapacity(32)
    let words: [UInt32] = [
      localState.0, localState.1, localState.2, localState.3,
      localState.4, localState.5, localState.6, localState.7,
    ]
    for word in words {
      digest.append(UInt8(truncatingIfNeeded: word >> 24))
      digest.append(UInt8(truncatingIfNeeded: word >> 16))
      digest.append(UInt8(truncatingIfNeeded: word >> 8))
      digest.append(UInt8(truncatingIfNeeded: word))
    }
    return digest
  }

  private static func compress(
    block: UnsafeRawBufferPointer,
    state: inout (UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32)
  ) {
    var schedule = [UInt32](repeating: 0, count: 64)
    for wordIndex in 0..<16 {
      let base = wordIndex * 4
      schedule[wordIndex] =
        (UInt32(block[base]) << 24)
        | (UInt32(block[base + 1]) << 16)
        | (UInt32(block[base + 2]) << 8)
        | UInt32(block[base + 3])
    }
    for wordIndex in 16..<64 {
      let s0Word = schedule[wordIndex - 15]
      let s1Word = schedule[wordIndex - 2]
      let s0 = rotateRight(s0Word, by: 7) ^ rotateRight(s0Word, by: 18) ^ (s0Word >> 3)
      let s1 = rotateRight(s1Word, by: 17) ^ rotateRight(s1Word, by: 19) ^ (s1Word >> 10)
      schedule[wordIndex] = schedule[wordIndex - 16] &+ s0 &+ schedule[wordIndex - 7] &+ s1
    }

    var a = state.0
    var b = state.1
    var c = state.2
    var d = state.3
    var e = state.4
    var f = state.5
    var g = state.6
    var h = state.7

    for round in 0..<64 {
      let sigma1 = rotateRight(e, by: 6) ^ rotateRight(e, by: 11) ^ rotateRight(e, by: 25)
      let choose = (e & f) ^ ((~e) & g)
      let temp1 = h &+ sigma1 &+ choose &+ roundConstants[round] &+ schedule[round]
      let sigma0 = rotateRight(a, by: 2) ^ rotateRight(a, by: 13) ^ rotateRight(a, by: 22)
      let majority = (a & b) ^ (a & c) ^ (b & c)
      let temp2 = sigma0 &+ majority

      h = g
      g = f
      f = e
      e = d &+ temp1
      d = c
      c = b
      b = a
      a = temp1 &+ temp2
    }

    state.0 = state.0 &+ a
    state.1 = state.1 &+ b
    state.2 = state.2 &+ c
    state.3 = state.3 &+ d
    state.4 = state.4 &+ e
    state.5 = state.5 &+ f
    state.6 = state.6 &+ g
    state.7 = state.7 &+ h
  }

  private static func rotateRight(_ value: UInt32, by bits: UInt32) -> UInt32 {
    (value >> bits) | (value << (32 - bits))
  }
}

/// Pure-Swift, zero-dependency FIPS 180-4 SHA-256 helpers shared across macOS and Linux.
public enum NotchSHA256 {
  /// Default chunk size used when streaming files and file descriptors (64 KiB).
  public static let chunkSize = 64 * 1024

  private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

  public static func digest(_ data: Data) -> [UInt8] {
    var hasher = NotchSHA256Hasher()
    hasher.update(data)
    return hasher.finalize()
  }

  public static func digest(_ bytes: [UInt8]) -> [UInt8] {
    var hasher = NotchSHA256Hasher()
    hasher.update(bytes)
    return hasher.finalize()
  }

  public static func digestData(_ data: Data) -> Data {
    Data(digest(data))
  }

  public static func hexDigest(_ data: Data) -> String {
    hexString(digest(data))
  }

  public static func hexDigest(_ bytes: [UInt8]) -> String {
    hexString(digest(bytes))
  }

  public static func hexDigest(_ string: String) -> String {
    var hasher = NotchSHA256Hasher()
    var copy = string
    copy.withUTF8 { buffer in
      hasher.update(UnsafeRawBufferPointer(buffer))
    }
    return hexString(hasher.finalize())
  }

  /// Streams SHA-256 from a file on disk in 64 KiB chunks so large files do not spike memory.
  public static func fileHexDigest(at url: URL) throws -> String {
    try streamFile(at: url, maxBytes: nil).hex
  }

  /// Streams SHA-256 from a file on disk while enforcing `maxBytes`.
  public static func fileHexDigest(at url: URL, maxBytes: Int64) throws -> String {
    let values = try? url.resourceValues(forKeys: [.fileSizeKey])
    if let fileSize = values?.fileSize, Int64(fileSize) > maxBytes {
      throw NotchSHA256Error.fileTooLarge(Int64(fileSize))
    }
    return try streamFile(at: url, maxBytes: maxBytes).hex
  }

  /// Streams SHA-256 from an open POSIX file descriptor starting at offset 0 using `pread`
  /// without taking ownership of closing `fd` or disturbing its current seek offset.
  public static func fileHexDigest(fileDescriptor: Int32) throws -> String {
    try streamFileDescriptor(fileDescriptor, maxBytes: nil, isCancelled: { false }).hex
  }

  /// Streams SHA-256 from an open POSIX file descriptor starting at offset 0 using `pread`
  /// without taking ownership of closing `fd`, enforcing `maxBytes` and checking cancellation.
  public static func fileHexDigest(
    fileDescriptor: Int32,
    maxBytes: Int64,
    isCancelled: () -> Bool = { false }
  ) throws -> (hex: String, bytesRead: Int64) {
    try streamFileDescriptor(fileDescriptor, maxBytes: maxBytes, isCancelled: isCancelled)
  }

  private static func streamFile(
    at url: URL,
    maxBytes: Int64?
  ) throws -> (hex: String, bytesRead: Int64) {
    let handle: FileHandle
    do {
      handle = try FileHandle(forReadingFrom: url)
    } catch {
      throw NotchSHA256Error.unreadableFile(error.localizedDescription)
    }
    defer { try? handle.close() }

    var hasher = NotchSHA256Hasher()
    var bytesRead: Int64 = 0
    while true {
      let chunk: Data?
      do {
        chunk = try handle.read(upToCount: chunkSize)
      } catch {
        throw NotchSHA256Error.unreadableFile(error.localizedDescription)
      }
      guard let chunk, !chunk.isEmpty else { break }
      bytesRead &+= Int64(chunk.count)
      if bytesRead < 0 {
        throw NotchSHA256Error.fileTooLarge(bytesRead)
      }
      if let maxBytes, bytesRead > maxBytes {
        throw NotchSHA256Error.fileTooLarge(bytesRead)
      }
      hasher.update(chunk)
    }
    return (hexString(hasher.finalize()), bytesRead)
  }

  private static func streamFileDescriptor(
    _ fd: Int32,
    maxBytes: Int64?,
    isCancelled: () -> Bool
  ) throws -> (hex: String, bytesRead: Int64) {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
      var hasher = NotchSHA256Hasher()
      var buffer = [UInt8](repeating: 0, count: chunkSize)
      var offset: Int64 = 0

      while true {
        if isCancelled() {
          throw NotchSHA256Error.cancelled
        }
        let readCount: Int = buffer.withUnsafeMutableBytes { raw in
          guard let base = raw.baseAddress else { return -1 }
          while true {
            let result = pread(fd, base, raw.count, off_t(offset))
            if result < 0 && errno == EINTR {
              continue
            }
            return result
          }
        }
        if readCount == 0 {
          break
        }
        if readCount < 0 {
          let code = errno
          throw NotchSHA256Error.unreadableFile(
            "Failed to read file descriptor \(fd) (errno \(code))."
          )
        }
        if isCancelled() {
          throw NotchSHA256Error.cancelled
        }
        offset &+= Int64(readCount)
        if offset < 0 {
          throw NotchSHA256Error.fileTooLarge(offset)
        }
        if let maxBytes, offset > maxBytes {
          throw NotchSHA256Error.fileTooLarge(offset)
        }
        buffer.withUnsafeBytes { raw in
          guard let base = raw.baseAddress else { return }
          hasher.update(UnsafeRawBufferPointer(start: base, count: readCount))
        }
      }
      return (hexString(hasher.finalize()), offset)
    #else
      throw NotchSHA256Error.unreadableFile(
        "File descriptor hashing is unsupported on this platform."
      )
    #endif
  }

  private static func hexString(_ bytes: [UInt8]) -> String {
    var out: [UInt8] = []
    out.reserveCapacity(bytes.count * 2)
    for byte in bytes {
      out.append(hexDigits[Int(byte >> 4)])
      out.append(hexDigits[Int(byte & 0x0F)])
    }
    return String(decoding: out, as: UTF8.self)
  }
}
