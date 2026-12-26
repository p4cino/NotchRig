/// One buffer of a Core Audio buffer list: `channels` interleaved channels of 32-bit floats.
/// Non-interleaved audio arrives as several buffers with one channel each.
struct MixBuffer {
  var samples: UnsafeBufferPointer<Float>
  var channels: Int
}

/// Averages all channels of all buffers into one mono stream.
///
/// The layout is derived from the buffers handed in on every callback, never from the format that
/// was read at setup. Called from the IO thread, so it allocates nothing: it reads the buffers
/// through `buffer(_:)` instead of building an array of them.
enum MonoMixdown {
  /// Number of mono frames the buffers hold: the shortest buffer decides.
  static func frameCount(bufferCount: Int, buffer: (Int) -> MixBuffer) -> Int {
    var frames = Int.max
    var channels = 0
    for index in 0..<bufferCount {
      let item = buffer(index)
      guard item.channels > 0 else { continue }
      channels += item.channels
      frames = min(frames, item.samples.count / item.channels)
    }
    return channels > 0 ? frames : 0
  }

  /// Mixes the buffers down to mono and appends the result to `ring`.
  static func mix(into ring: SampleRing, bufferCount: Int, buffer: (Int) -> MixBuffer) {
    var totalChannels = 0
    for index in 0..<bufferCount {
      let channels = buffer(index).channels
      if channels > 0 { totalChannels += channels }
    }
    let frames = frameCount(bufferCount: bufferCount, buffer: buffer)
    guard totalChannels > 0, frames > 0 else { return }
    let scale = 1 / Float(totalChannels)
    ring.write(frameCount: frames) { frame in
      var sum: Float = 0
      for index in 0..<bufferCount {
        let item = buffer(index)
        guard item.channels > 0 else { continue }
        let base = frame * item.channels
        for channel in 0..<item.channels {
          let value = item.samples[base + channel]
          // A NaN or infinity would poison every level computed from this stream.
          sum += value.isFinite ? value : 0
        }
      }
      return sum * scale
    }
  }

  /// Convenience over arrays of buffers, for tests and for callers that are not real-time.
  static func mix(into ring: SampleRing, buffers: UnsafeBufferPointer<MixBuffer>) {
    mix(into: ring, bufferCount: buffers.count) { buffers[$0] }
  }
}
