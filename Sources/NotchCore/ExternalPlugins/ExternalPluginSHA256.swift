import Foundation

#if canImport(CryptoKit)
  import CryptoKit
#endif
#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// Computes lowercase hexadecimal SHA-256 digests across macOS (`CryptoKit`) and Linux (pure Swift
/// FIPS 180-4).
enum ExternalPluginSHA256 {
  enum DigestError: Error, Equatable {
    case unreadableFile(String)
    case fileTooLarge(Int64)
  }

  /// Upper bound on external plugin executable size hashed in-process (128 MiB).
  static let maxFileBytes: Int64 = 128 * 1024 * 1024
  private static let chunkSize = 64 * 1024

  static func hexDigest(of data: Data) -> String {
    #if canImport(CryptoKit)
      let digest = CryptoKit.SHA256.hash(data: data)
      return hexString(digest)
    #else
      var hasher = PureSwiftSHA256()
      hasher.update(with: data)
      return hexString(hasher.finalize())
    #endif
  }

  static func hexDigest(ofFileAt url: URL) throws -> String {
    let values = try? url.resourceValues(forKeys: [.fileSizeKey])
    if let fileSize = values?.fileSize, Int64(fileSize) > maxFileBytes {
      throw DigestError.fileTooLarge(Int64(fileSize))
    }

    let handle: FileHandle
    do {
      handle = try FileHandle(forReadingFrom: url)
    } catch {
      throw DigestError.unreadableFile(error.localizedDescription)
    }
    defer { try? handle.close() }

    return try hexDigest(ofFileHandle: handle)
  }

  /// Computes SHA-256 directly from an already-open POSIX file descriptor (reading from offset 0
  /// without taking ownership of closing `fd`).
  static func hexDigest(ofFileDescriptor fd: Int32) throws -> String {
    #if canImport(Darwin)
      guard lseek(fd, 0, SEEK_SET) == 0 else {
        throw DigestError.unreadableFile("Failed to seek executable file descriptor.")
      }
    #elseif canImport(Glibc)
      guard lseek(fd, 0, SEEK_SET) == 0 else {
        throw DigestError.unreadableFile("Failed to seek executable file descriptor.")
      }
    #endif
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    return try hexDigest(ofFileHandle: handle)
  }

  private static func hexDigest(ofFileHandle handle: FileHandle) throws -> String {
    var bytesRead: Int64 = 0
    #if canImport(CryptoKit)
      var hasher = CryptoKit.SHA256()
      while let chunk = try readChunk(from: handle), !chunk.isEmpty {
        bytesRead += Int64(chunk.count)
        guard bytesRead <= maxFileBytes else { throw DigestError.fileTooLarge(bytesRead) }
        hasher.update(data: chunk)
      }
      return hexString(hasher.finalize())
    #else
      var hasher = PureSwiftSHA256()
      while let chunk = try readChunk(from: handle), !chunk.isEmpty {
        bytesRead += Int64(chunk.count)
        guard bytesRead <= maxFileBytes else { throw DigestError.fileTooLarge(bytesRead) }
        hasher.update(with: chunk)
      }
      return hexString(hasher.finalize())
    #endif
  }

  private static func readChunk(from handle: FileHandle) throws -> Data? {
    do {
      return try handle.read(upToCount: chunkSize)
    } catch {
      throw DigestError.unreadableFile(error.localizedDescription)
    }
  }

  private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

  private static func hexString(_ bytes: some Sequence<UInt8>) -> String {
    var out: [UInt8] = []
    out.reserveCapacity(64)
    for byte in bytes {
      out.append(hexDigits[Int(byte >> 4)])
      out.append(hexDigits[Int(byte & 0x0F)])
    }
    return String(decoding: out, as: UTF8.self)
  }
}

#if !canImport(CryptoKit)
  /// Streaming pure Swift FIPS 180-4 SHA-256 implementation for Linux builds.
  private struct PureSwiftSHA256 {
    private static let initialState: [UInt32] = [
      0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a,
      0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19,
    ]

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

    mutating func update(with data: Data) {
      totalLength &+= UInt64(data.count)
      buffer.append(contentsOf: data)
      var offset = 0
      while buffer.count - offset >= 64 {
        compress(chunkStart: offset)
        offset += 64
      }
      if offset > 0 {
        buffer.removeFirst(offset)
      }
    }

    mutating func finalize() -> [UInt8] {
      let bitLength = totalLength &* 8
      buffer.append(0x80)
      let remainder = buffer.count % 64
      let zeroPaddingCount = remainder <= 56 ? (56 - remainder) : (120 - remainder)
      if zeroPaddingCount > 0 {
        buffer.append(contentsOf: repeatElement(UInt8(0), count: zeroPaddingCount))
      }
      for shift in stride(from: 56, through: 0, by: -8) {
        buffer.append(UInt8(truncatingIfNeeded: bitLength >> shift))
      }
      var offset = 0
      while offset < buffer.count {
        compress(chunkStart: offset)
        offset += 64
      }
      var digest: [UInt8] = []
      digest.reserveCapacity(32)
      for word in state {
        for shift in stride(from: 24, through: 0, by: -8) {
          digest.append(UInt8(truncatingIfNeeded: word >> shift))
        }
      }
      return digest
    }

    private mutating func compress(chunkStart: Int) {
      var schedule = [UInt32](repeating: 0, count: 64)
      for wordIndex in 0..<16 {
        let base = chunkStart + wordIndex * 4
        schedule[wordIndex] =
          (UInt32(buffer[base]) << 24)
          | (UInt32(buffer[base + 1]) << 16)
          | (UInt32(buffer[base + 2]) << 8)
          | UInt32(buffer[base + 3])
      }
      for wordIndex in 16..<64 {
        let s0Word = schedule[wordIndex - 15]
        let s1Word = schedule[wordIndex - 2]
        let s0 = rotateRight(s0Word, by: 7) ^ rotateRight(s0Word, by: 18) ^ (s0Word >> 3)
        let s1 = rotateRight(s1Word, by: 17) ^ rotateRight(s1Word, by: 19) ^ (s1Word >> 10)
        schedule[wordIndex] = schedule[wordIndex - 16] &+ s0 &+ schedule[wordIndex - 7] &+ s1
      }

      var a = state[0]
      var b = state[1]
      var c = state[2]
      var d = state[3]
      var e = state[4]
      var f = state[5]
      var g = state[6]
      var h = state[7]

      for round in 0..<64 {
        let sigma1 = rotateRight(e, by: 6) ^ rotateRight(e, by: 11) ^ rotateRight(e, by: 25)
        let choose = (e & f) ^ ((~e) & g)
        let temp1 = h &+ sigma1 &+ choose &+ Self.roundConstants[round] &+ schedule[round]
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

      state[0] = state[0] &+ a
      state[1] = state[1] &+ b
      state[2] = state[2] &+ c
      state[3] = state[3] &+ d
      state[4] = state[4] &+ e
      state[5] = state[5] &+ f
      state[6] = state[6] &+ g
      state[7] = state[7] &+ h
    }

    private func rotateRight(_ value: UInt32, by bits: UInt32) -> UInt32 {
      (value >> bits) | (value << (32 - bits))
    }
  }
#endif
