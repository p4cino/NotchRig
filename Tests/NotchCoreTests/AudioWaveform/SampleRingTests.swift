import Foundation
import Synchronization
import Testing

@testable import PluginAudioWaveform

struct AudioWaveformSampleRingTests {
  private let ring = SampleRing()

  private func write(_ range: Range<Int>) {
    ring.write(frameCount: range.count) { Float(range.lowerBound + $0) }
  }

  private func read(_ reader: inout SampleRingReader) -> [Float] {
    var samples: [Float] = []
    reader.read(into: &samples)
    return samples
  }

  @Test func readerReceivesWhatWasWrittenOnceAndInOrder() {
    var reader = SampleRingReader(ring: ring)
    write(0..<100)
    #expect(read(&reader) == (0..<100).map(Float.init))
    #expect(read(&reader).isEmpty)
    write(100..<110)
    #expect(read(&reader) == (100..<110).map(Float.init))
    #expect(reader.droppedCount == 0)
  }

  @Test func theIndexWrapsAroundTheRing() {
    var reader = SampleRingReader(ring: ring)
    var next = 0
    // Several times the capacity, always read in time.
    for _ in 0..<20 {
      write(next..<(next + 3_000))
      #expect(read(&reader) == (next..<(next + 3_000)).map(Float.init))
      next += 3_000
    }
    #expect(ring.totalWritten == UInt64(next))
    #expect(reader.droppedCount == 0)
  }

  @Test func aReaderThatFellBehindDropsTheOldestSamples() {
    var reader = SampleRingReader(ring: ring)
    let total = SampleRing.capacity * 2 + 123
    var next = 0
    while next < total {
      let count = min(SampleRing.maximumWrite, total - next)
      write(next..<(next + count))
      next += count
    }
    let samples = read(&reader)
    let window = Int(SampleRingReader.window)
    #expect(samples == ((total - window)..<total).map(Float.init))
    #expect(reader.droppedCount == UInt64(total - window))
    #expect(read(&reader).isEmpty)
  }

  @Test func aNewReaderStartsAtTheNewestSample() {
    write(0..<500)
    var reader = SampleRingReader(ring: ring)
    #expect(reader.index == 500)
    #expect(read(&reader).isEmpty)
    write(500..<510)
    #expect(read(&reader) == (500..<510).map(Float.init))
  }

  @Test func anOversizedWriteKeepsTheNewestSamples() {
    var reader = SampleRingReader(ring: ring)
    write(0..<(SampleRing.maximumWrite + 904))
    let samples = read(&reader)
    #expect(samples.count == SampleRing.maximumWrite)
    #expect(samples.first == 904)
    #expect(samples.last == Float(SampleRing.maximumWrite + 903))
  }

  @Test func slotsOverwrittenDuringAReadAreDiscarded() {
    var reader = SampleRingReader(ring: ring)
    // One full ring is waiting. The reader loads its newest window, and while it does the
    // producer laps the ring twice.
    var next = 0
    while next < SampleRing.capacity {
      write(next..<(next + SampleRing.maximumWrite))
      next += SampleRing.maximumWrite
    }
    var samples: [Float] = []
    reader.read(into: &samples) {
      write(next..<(next + SampleRing.maximumWrite))
      write((next + SampleRing.maximumWrite)..<(next + 2 * SampleRing.maximumWrite))
    }
    let window = Int(SampleRingReader.window)
    let latest = SampleRing.capacity + 2 * SampleRing.maximumWrite
    // Only samples that can no longer have been overwritten survive.
    #expect(samples == ((latest - window)..<SampleRing.capacity).map(Float.init))
    #expect(
      reader.droppedCount
        == UInt64(SampleRing.maximumWrite + (latest - window - SampleRing.maximumWrite)))
    // The next read continues from what was written meanwhile.
    #expect(read(&reader) == (SampleRing.capacity..<latest).map(Float.init))
  }
}

/// Runs the producer on a real thread. It asserts invariants, never timing: the counts are fixed,
/// and whatever the interleaving, a read returns consecutive samples that are newer than the last.
struct AudioWaveformSampleRingStressTests {
  private final class Finished: Sendable {
    let flag = Atomic<Bool>(false)
  }

  @Test func readerSeesOrderedConsecutiveSamplesWhileAThreadWrites() {
    let ring = SampleRing()
    let finished = Finished()
    let total = 300_000
    let batch = 480
    var reader = SampleRingReader(ring: ring)

    let producer = Thread {
      var next = 0
      while next < total {
        let count = min(batch, total - next)
        let start = next
        ring.write(frameCount: count) { Float(start + $0) }
        next += count
      }
      finished.flag.store(true, ordering: .releasing)
    }
    producer.start()

    var delivered = 0
    var lastValue: Float = -1
    var isConsecutive = true
    var isOrdered = true
    var samples: [Float] = []
    func drain() {
      reader.read(into: &samples)
      for (offset, value) in samples.enumerated() {
        if value <= lastValue { isOrdered = false }
        if offset > 0, value != samples[offset - 1] + 1 { isConsecutive = false }
      }
      if let last = samples.last { lastValue = last }
      delivered += samples.count
    }
    while !finished.flag.load(ordering: .acquiring) {
      drain()
    }
    drain()

    #expect(isOrdered)
    #expect(isConsecutive)
    #expect(ring.totalWritten == UInt64(total))
    #expect(UInt64(delivered) + reader.droppedCount == UInt64(total))
    #expect(lastValue == Float(total - 1))
  }
}
