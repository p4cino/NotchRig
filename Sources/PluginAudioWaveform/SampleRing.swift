import Synchronization

/// Fixed-size single-producer single-consumer ring of mono samples, shared between the Core Audio
/// IO thread (the producer) and the main actor (through a `SampleRingReader`).
///
/// Real-time rules: `write` allocates nothing, takes no lock and makes no call into Swift
/// concurrency or Objective-C. Samples are stored as `Float` bit patterns in `Atomic<UInt32>`
/// slots, so a concurrent read is never a data race, and `written` counts every sample ever
/// accepted. The producer stores slots with relaxed ordering and then publishes the new total with
/// a releasing store; the reader pairs that with an acquiring load (see `SampleRingReader`).
///
/// Storage is `InlineArray`, so there is no pointer to free and no `@unchecked Sendable`: a class
/// whose only stored properties are atomics is `Sendable`. One ring serves one capture session.
final class SampleRing: Sendable {
  /// Slots in the ring. The `InlineArray` length below must match.
  static let capacity = 16_384
  /// The most samples one `write` accepts. Larger callbacks keep only their newest samples.
  ///
  /// A write overwrites slots before it publishes them, so the reader must not trust the oldest
  /// `maximumWrite` slots of the ring: `SampleRingReader.window` leaves exactly that margin.
  static let maximumWrite = 4_096

  private static let mask = UInt64(capacity - 1)

  private let slots: InlineArray<16_384, Atomic<UInt32>>
  private let written = Atomic<UInt64>(0)

  init() {
    slots = InlineArray { _ in Atomic<UInt32>(0) }
  }

  /// Number of samples written since the ring was created.
  var totalWritten: UInt64 { written.load(ordering: .acquiring) }

  /// Appends `frameCount` samples produced by `sample`, then publishes them in one step.
  /// Producer side only; never call it from two threads.
  func write(frameCount: Int, _ sample: (Int) -> Float) {
    guard frameCount > 0 else { return }
    let count = min(frameCount, Self.maximumWrite)
    // Only the newest samples survive an oversized callback.
    let skipped = frameCount - count
    // The producer is the only writer of `written`, so a relaxed load sees its own last store.
    let start = written.load(ordering: .relaxed)
    for offset in 0..<count {
      let slot = Int(truncatingIfNeeded: (start &+ UInt64(offset)) & Self.mask)
      slots[slot].store(sample(skipped + offset).bitPattern, ordering: .relaxed)
    }
    written.store(start &+ UInt64(count), ordering: .releasing)
  }

  /// Reader side. Loads one slot without ordering; the caller supplies it.
  fileprivate func loadSlot(at index: UInt64) -> Float {
    Float(bitPattern: slots[Int(truncatingIfNeeded: index & Self.mask)].load(ordering: .relaxed))
  }

  fileprivate func loadTotalRelaxed() -> UInt64 {
    written.load(ordering: .relaxed)
  }
}

/// The consumer of a `SampleRing`, with its own read position. It is a value owned by the model of
/// one session, so a new session always starts with a fresh reader.
struct SampleRingReader {
  /// Samples the reader can rely on: the oldest `SampleRing.maximumWrite` slots may be overwritten
  /// by a write that has not been published yet.
  static let window = UInt64(SampleRing.capacity - SampleRing.maximumWrite)

  private let ring: SampleRing
  /// Index of the next sample to read.
  private(set) var index: UInt64
  /// Samples lost because the reader fell behind, or because a write overtook a read.
  private(set) var droppedCount: UInt64 = 0

  /// Starts at the newest sample: nothing written before the reader existed is delivered.
  init(ring: SampleRing) {
    self.ring = ring
    index = ring.totalWritten
  }

  /// Replaces `samples` with everything written since the last call, oldest first.
  ///
  /// `afterLoads` runs once the slots are loaded and before they are validated. Production code
  /// leaves it empty; a test uses it to make the producer overtake the reader deterministically.
  mutating func read(into samples: inout [Float], afterLoads: () -> Void = {}) {
    samples.removeAll(keepingCapacity: true)
    let end = ring.totalWritten
    var start = index
    guard end > start else { return }
    if end - start > Self.window {
      // Behind by more than the ring holds: drop the oldest samples and carry on with the rest.
      droppedCount += end - Self.window - start
      start = end - Self.window
    }
    samples.reserveCapacity(Int(end - start))
    var cursor = start
    while cursor < end {
      samples.append(ring.loadSlot(at: cursor))
      cursor += 1
    }
    afterLoads()
    // Orders the slot loads above before the re-read of the total below.
    atomicMemoryFence(ordering: .acquiring)
    let latest = ring.loadTotalRelaxed()
    // Slots below `oldestValid` may have been overwritten while they were read.
    let oldestValid = latest > Self.window ? latest - Self.window : 0
    if oldestValid > start {
      let lost = min(oldestValid, end) - start
      droppedCount += lost
      samples.removeFirst(Int(lost))
    }
    index = end
  }
}
