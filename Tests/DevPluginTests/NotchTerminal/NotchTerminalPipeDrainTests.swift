#if os(macOS)
  import Darwin
  import Foundation
  import Testing

  @testable import PluginNotchTerminal

  /// Scripted `read(2)` / `waitpid(2)` results: no pipe, no process, no flood.
  @Suite("NotchTerminalPipeDrain")
  struct NotchTerminalPipeDrainTests {
    private enum ReadStep {
      case bytes(Int)
      case eof
      case failure(Int32)
    }

    /// Replays `steps`, then keeps returning `fallback` forever (an endless flood by default).
    private final class ScriptedReads {
      var steps: [ReadStep]
      let fallback: ReadStep
      private(set) var callCount = 0

      init(_ steps: [ReadStep], fallback: ReadStep) {
        self.steps = steps
        self.fallback = fallback
      }

      func next(_ raw: UnsafeMutableRawBufferPointer) -> (count: Int, errnoValue: Int32) {
        callCount += 1
        let step = steps.isEmpty ? fallback : steps.removeFirst()
        switch step {
        case .bytes(let wanted): return (min(wanted, raw.count), 0)
        case .eof: return (0, 0)
        case .failure(let code): return (-1, code)
        }
      }
    }

    private func drain(
      _ reads: ScriptedReads,
      maxBytes: Int = TerminalPipeDrain.maximumBytesPerCycle
    ) -> (outcome: TerminalPipeDrain.Outcome, consumed: Int) {
      var buffer = [UInt8](repeating: 0x41, count: 16 * 1024)
      var consumed = 0
      let outcome = TerminalPipeDrain.drain(
        maxBytes: maxBytes,
        buffer: &buffer,
        read: { reads.next($0) },
        consume: { consumed += $0.count }
      )
      return (outcome, consumed)
    }

    @Test("An endless flood returns after one cycle's byte cap instead of never")
    func floodStopsAtTheCycleCap() {
      let reads = ScriptedReads([], fallback: .bytes(16 * 1024))
      let result = drain(reads)

      #expect(result.outcome.hitCycleLimit)
      #expect(!result.outcome.reachedEOF)
      #expect(result.outcome.receivedBytes)
      #expect(result.outcome.bytesRead == TerminalPipeDrain.maximumBytesPerCycle)
      #expect(result.consumed == TerminalPipeDrain.maximumBytesPerCycle)
      #expect(reads.callCount == TerminalPipeDrain.maximumBytesPerCycle / (16 * 1024))
    }

    @Test("The cycle cap equals the retained output cap, so truncation semantics are unchanged")
    func cycleCapMatchesRetainedOutputCap() {
      #expect(TerminalPipeDrain.maximumBytesPerCycle == TerminalOutputBuffer.defaultCapacity)
    }

    @Test("A flood still ends in the 256 KiB tail with wasTruncated set")
    func floodedChunksStillFillTheRingBufferTail() {
      var output = TerminalOutputBuffer()
      var buffer = [UInt8](repeating: 0x42, count: 16 * 1024)
      let reads = ScriptedReads([], fallback: .bytes(16 * 1024))
      // Three cycles of a flood: memory stays at the cap, truncation is reported.
      for _ in 0..<3 {
        _ = TerminalPipeDrain.drain(
          buffer: &buffer,
          read: { reads.next($0) },
          consume: { output.append($0) }
        )
      }
      #expect(output.wasTruncated)
      #expect(output.bytes.count == TerminalOutputBuffer.defaultCapacity)
    }

    @Test("A short burst followed by EAGAIN drains fully and reports no cap")
    func emptyPipeStopsOnEAGAIN() {
      let reads = ScriptedReads([.bytes(100), .bytes(50), .failure(EAGAIN)], fallback: .eof)
      let result = drain(reads)

      #expect(result.outcome.receivedBytes)
      #expect(!result.outcome.hitCycleLimit)
      #expect(!result.outcome.reachedEOF)
      #expect(result.consumed == 150)
    }

    @Test("EINTR is retried and does not count towards the cap")
    func eintrIsRetried() {
      let reads = ScriptedReads(
        [.failure(EINTR), .failure(EINTR), .bytes(10), .failure(EINTR), .eof], fallback: .eof)
      let result = drain(reads)

      #expect(result.consumed == 10)
      #expect(result.outcome.reachedEOF)
      #expect(!result.outcome.hitCycleLimit)
    }

    @Test("EOF and unexpected errors both end the reader")
    func eofAndUnexpectedErrorsEndTheStream() {
      #expect(drain(ScriptedReads([.eof], fallback: .eof)).outcome.reachedEOF)
      #expect(drain(ScriptedReads([.failure(EIO)], fallback: .eof)).outcome.reachedEOF)
    }

    @Test("A custom cap smaller than one chunk still consumes that chunk and stops")
    func capSmallerThanOneReadStopsAfterThatRead() {
      let reads = ScriptedReads([], fallback: .bytes(16 * 1024))
      let result = drain(reads, maxBytes: 1_000)

      #expect(result.outcome.hitCycleLimit)
      #expect(reads.callCount == 1)
      #expect(result.consumed == 16 * 1024)
    }

    // MARK: waitpid retry

    @Test("The fallback waitpid retries on EINTR until the child is reaped")
    func reapRetriesOnEINTR() {
      var calls = 0
      let result = TerminalChildReaper.reap(pid: 4242) { pid, status in
        calls += 1
        if calls <= 3 { return (-1, EINTR) }
        status = 7 << 8
        return (pid, 0)
      }
      #expect(calls == 4)
      #expect(result.reaped == 4242)
      #expect(result.status == 7 << 8)
    }

    @Test("A real waitpid failure is reported once, without looping")
    func reapStopsOnOtherErrors() {
      var calls = 0
      let result = TerminalChildReaper.reap(pid: 4242) { _, _ in
        calls += 1
        return (-1, ECHILD)
      }
      #expect(calls == 1)
      #expect(result.reaped == -1)
      #expect(result.errnoValue == ECHILD)
    }
  }
#endif
