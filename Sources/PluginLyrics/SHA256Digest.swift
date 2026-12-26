import Foundation

/// Pure Swift FIPS 180-4 SHA-256 implementation portable across Darwin and Linux.
enum SHA256Digest {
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

  private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

  static func hexDigest(of string: String) -> String {
    hexDigest(of: Data(string.utf8))
  }

  static func hexDigest(of data: Data) -> String {
    var padded = Array(data)
    let bitLength = UInt64(padded.count) &* 8
    padded.append(0x80)
    let remainder = padded.count % 64
    let zeroPaddingCount = remainder <= 56 ? (56 - remainder) : (120 - remainder)
    if zeroPaddingCount > 0 {
      padded.append(contentsOf: repeatElement(UInt8(0), count: zeroPaddingCount))
    }
    for shift in stride(from: 56, through: 0, by: -8) {
      padded.append(UInt8(truncatingIfNeeded: bitLength >> shift))
    }

    var state = initialState
    var schedule = [UInt32](repeating: 0, count: 64)

    for chunkStart in stride(from: 0, to: padded.count, by: 64) {
      for wordIndex in 0..<16 {
        let base = chunkStart + wordIndex * 4
        schedule[wordIndex] =
          (UInt32(padded[base]) << 24)
          | (UInt32(padded[base + 1]) << 16)
          | (UInt32(padded[base + 2]) << 8)
          | UInt32(padded[base + 3])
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

      state[0] = state[0] &+ a
      state[1] = state[1] &+ b
      state[2] = state[2] &+ c
      state[3] = state[3] &+ d
      state[4] = state[4] &+ e
      state[5] = state[5] &+ f
      state[6] = state[6] &+ g
      state[7] = state[7] &+ h
    }

    var ascii = [UInt8]()
    ascii.reserveCapacity(64)
    for word in state {
      for shift in stride(from: 28, through: 0, by: -4) {
        let nibble = Int((word >> shift) & 0x0f)
        ascii.append(hexDigits[nibble])
      }
    }
    return String(decoding: ascii, as: UTF8.self)
  }

  private static func rotateRight(_ value: UInt32, by bits: UInt32) -> UInt32 {
    (value >> bits) | (value << (32 - bits))
  }
}
