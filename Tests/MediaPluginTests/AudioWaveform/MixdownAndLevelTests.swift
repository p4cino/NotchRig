import Testing

@testable import PluginAudioWaveform

struct AudioWaveformMonoMixdownTests {
  /// Mixes the buffers through the real function and returns what the main side would read.
  private func mixed(
    _ buffers: [(samples: [Float], channels: Int)], trailing: Int = .max
  ) -> [Float] {
    let ring = SampleRing()
    var reader = SampleRingReader(ring: ring)
    let pointers = buffers.map { buffer in
      let pointer = UnsafeMutablePointer<Float>.allocate(capacity: max(1, buffer.samples.count))
      pointer.initialize(from: buffer.samples, count: buffer.samples.count)
      return pointer
    }
    defer {
      for pointer in pointers {
        pointer.deallocate()
      }
    }
    let views = zip(pointers, buffers).map { pointer, buffer in
      MixBuffer(
        samples: UnsafeBufferPointer(start: pointer, count: buffer.samples.count),
        channels: buffer.channels)
    }
    views.withUnsafeBufferPointer { MonoMixdown.mix(into: ring, buffers: $0, trailing: trailing) }
    var samples: [Float] = []
    reader.read(into: &samples)
    return samples
  }

  @Test func interleavedStereoIsAveraged() {
    #expect(mixed([([1, 0, 0.5, 0.5, -1, 1], 2)]) == [0.5, 0.5, 0])
  }

  @Test func onlyTheTrailingTapBuffersAreMixedSoAMicrophoneStreamIsIgnored() {
    // A duplex output device lists its microphone stream before the tap's stream.
    let microphone: (samples: [Float], channels: Int) = ([1, 1, 1, 1], 1)
    let tap: (samples: [Float], channels: Int) = ([0.5, -0.5, 0.25, 0.25], 2)
    #expect(mixed([microphone, tap], trailing: 1) == [0, 0.25])
    #expect(mixed([tap], trailing: 1) == [0, 0.25])
    // More trailing buffers than there are buffers mixes them all.
    #expect(mixed([tap], trailing: 4) == [0, 0.25])
  }

  @Test func planarBuffersAreAveragedFrameByFrame() {
    #expect(mixed([([1, 0.5, -1], 1), ([0, 0.5, 1], 1)]) == [0.5, 0.5, 0])
  }

  @Test func interleavedAndPlanarLayoutsGiveTheSameMono() {
    let left: [Float] = [0.2, 0.4, 0.6, 0.8]
    let right: [Float] = [-0.2, 0.0, 0.2, 0.4]
    let interleaved = zip(left, right).flatMap { [$0, $1] }
    #expect(mixed([(interleaved, 2)]) == mixed([(left, 1), (right, 1)]))
  }

  @Test func monoPassesThrough() {
    #expect(mixed([([0.25, -0.5], 1)]) == [0.25, -0.5])
  }

  @Test func threeInterleavedChannelsAreAveraged() {
    let mono = mixed([([0.3, 0.3, 0.3, 0.6, 0, 0], 3)])
    #expect(mono.count == 2)
    #expect(abs(mono[0] - 0.3) < 0.0001)
    #expect(abs(mono[1] - 0.2) < 0.0001)
  }

  @Test func theShortestBufferDecidesTheFrameCount() {
    #expect(mixed([([1, 1, 1, 1], 1), ([1, 1], 1)]) == [1, 1])
  }

  @Test func aPartialTrailingFrameIsIgnored() {
    #expect(mixed([([1, 1, 1], 2)]) == [1])
  }

  @Test func nonFiniteSamplesBecomeSilence() {
    #expect(mixed([([.nan, .infinity, 1, 1], 2)]) == [0, 1])
  }

  @Test func buffersWithoutChannelsOrSamplesWriteNothing() {
    #expect(mixed([]).isEmpty)
    #expect(mixed([([], 2)]).isEmpty)
    #expect(mixed([([1, 2], 0)]).isEmpty)
  }
}

struct AudioWaveformLevelMeterTests {
  @Test func silenceAndNoSamplesAreExactlyZero() {
    #expect(LevelMeter.level(of: []) == 0)
    #expect(LevelMeter.level(of: [0, 0, 0, 0]) == 0)
    var meter = LevelMeter()
    meter.push([0, 0, 0], deltaTime: 1 / 30)
    meter.push([], deltaTime: 1 / 30)
    #expect(meter.levels.allSatisfy { $0 == 0 })
  }

  @Test func fullScaleIsOne() {
    #expect(LevelMeter.level(of: [1, -1, 1, -1]) == 1)
    #expect(LevelMeter.level(of: [2, 2]) == 1, "clamped")
  }

  @Test func levelFollowsDecibels() {
    // 0.1 is -20 dB, a third of the way up from the -60 dB floor.
    #expect(abs(LevelMeter.level(of: [0.1, -0.1]) - 2.0 / 3.0) < 0.001)
    #expect(LevelMeter.level(of: [0.0001, 0.0001]) == 0, "below the floor")
  }

  @Test func theBarRisesFastAndConvergesToTheTarget() {
    var meter = LevelMeter()
    meter.push([1, 1], deltaTime: 1 / 30)
    let first = meter.levels.last ?? 0
    #expect(first > 0.5 && first < 1)
    for _ in 0..<10 {
      meter.push([1, 1], deltaTime: 1 / 30)
    }
    #expect((meter.levels.last ?? 0) > 0.99)
  }

  @Test func theBarFallsSlowerThanItRises() {
    var meter = LevelMeter()
    for _ in 0..<30 {
      meter.push([1, 1], deltaTime: 1 / 30)
    }
    let peak = meter.levels.last ?? 0
    meter.push([0, 0], deltaTime: 1 / 30)
    let released = meter.levels.last ?? 0
    #expect(released < peak)
    #expect(released > 0.5, "one frame of silence must not empty the bar")
  }

  @Test func aBarThatDecayedIsExactlyZero() {
    var meter = LevelMeter()
    meter.push([1, 1], deltaTime: 1 / 30)
    for _ in 0..<200 {
      meter.push([], deltaTime: 1 / 30)
    }
    #expect(meter.levels.allSatisfy { $0 == 0 })
  }

  @Test func newBarsEnterOnTheRightAndOldOnesScrollLeft() {
    var meter = LevelMeter(barCount: 4)
    meter.push([1, 1], deltaTime: 1)
    meter.push([0, 0], deltaTime: 1)
    #expect(meter.levels.count == 4)
    #expect(meter.levels[2] > meter.levels[3])
    #expect(meter.levels[0] == 0 && meter.levels[1] == 0)
  }

  @Test func resetFlattensEveryBar() {
    var meter = LevelMeter()
    meter.push([1, 1], deltaTime: 1)
    meter.reset()
    #expect(meter.levels.allSatisfy { $0 == 0 })
    #expect(meter.levels.count == LevelMeter.defaultBarCount)
  }
}
