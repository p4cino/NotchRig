import Synchronization

/// Fixed-size single-producer single-consumer ring of mono samples, shared between the Core Audio
/// IO thread (the producer) and the main actor (through a `SampleRingReader`).
///
/// Real-time rules: `write` allocates nothing, takes no lock and makes no call into Swift
/// concurrency or Objective-C. Samples are stored as `Float` bit patterns in `Atomic<UInt32>`
/// slots, so a concurrent read is never a data race. Two counters frame every write:
/// `claimed` says "slots up to here are being overwritten" and is stored (relaxed) before the slots,
/// separated from them by a releasing fence; `written` says "everything up to here is complete" and
/// is stored with release ordering after them. A reader that loaded slots checks `claimed` again
/// after an acquiring fence, which tells it exactly which slots may have been overwritten under it
/// (see `SampleRingReader`).
///
/// Storage is `InlineArray`, so there is no pointer to free and no `@unchecked Sendable`: a class
/// whose only stored properties are atomics is `Sendable`. One ring serves one capture session.
final class SampleRing: Sendable {
  /// Slots in the ring. The `InlineArray` length below must match.
  static let capacity = 16_384
  /// The most samples one `write` accepts. Larger callbacks keep only their newest samples.
  static let maximumWrite = 4_096

  private static let mask = UInt64(capacity - 1)

  private let slots: InlineArray<16_384, Atomic<UInt32>>
  /// Samples completely written. Producer: release store. Reader: acquire load.
  private let written = Atomic<UInt64>(0)
  /// Samples completely written or being written.
  private let claimed = Atomic<UInt64>(0)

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
    let end = start &+ UInt64(count)
    claimed.store(end, ordering: .relaxed)
    // Orders the claim before every slot store below, for a reader that sees any of them.
    atomicMemoryFence(ordering: .releasing)
    for offset in 0..<count {
      let slot = Int(truncatingIfNeeded: (start &+ UInt64(offset)) & Self.mask)
      slots[slot].store(sample(skipped + offset).bitPattern, ordering: .relaxed)
    }
    written.store(end, ordering: .releasing)
  }

  /// Reader side. Loads one slot without ordering; the caller supplies it.
  fileprivate func loadSlot(at index: UInt64) -> Float {
    Float(bitPattern: slots[Int(truncatingIfNeeded: index & Self.mask)].load(ordering: .relaxed))
  }

  /// Reader side, after the fence: how far the producer may have overwritten.
  fileprivate func loadClaimedRelaxed() -> UInt64 {
    claimed.load(ordering: .relaxed)
  }
}

/// The consumer of a `SampleRing`, with its own read position. It is a value owned by the model of
/// one session, so a new session always starts with a fresh reader.
struct SampleRingReader {
  /// How many of the newest samples the ring holds.
  static let window = UInt64(SampleRing.capacity)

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
    // Orders the slot loads above before the re-read of the claim below. If a load saw a sample
    // of a later write, the claim of that write is visible here.
    atomicMemoryFence(ordering: .acquiring)
    let claimed = ring.loadClaimedRelaxed()
    // Slots below `oldestValid` may have been overwritten while they were read.
    let oldestValid = claimed > Self.window ? claimed - Self.window : 0
    if oldestValid > start {
      let lost = min(oldestValid, end) - start
      droppedCount += lost
      samples.removeFirst(Int(lost))
    }
    index = end
  }
}
