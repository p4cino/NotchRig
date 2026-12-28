#if os(macOS)
  import Darwin
  import Foundation

  /// The system-call-facing loops of the terminal runner, with the calls injected so tests can
  /// script them (a flood, `EINTR`, `EAGAIN`) without a real pipe or a real process.
  enum TerminalPipeDrain {
    /// Most bytes one `drain` call consumes before handing control back to the reader loop.
    ///
    /// A child that writes faster than we read (`yes`) never makes `read` return `EAGAIN`, so an
    /// unbounded drain would never return: no snapshot would be published, a kill request on the
    /// wake pipe would never be looked at, and every chunk would be copied for nothing. The cap
    /// equals the retained-output cap, because anything beyond it would push older bytes out of
    /// `TerminalOutputBuffer` anyway; the ring buffer still bounds memory and truncation reporting
    /// is unchanged. `poll` reports the pipe readable again immediately, so no output is lost.
    static let maximumBytesPerCycle = TerminalOutputBuffer.defaultCapacity

    struct Outcome: Equatable {
      var receivedBytes = false
      var reachedEOF = false
      /// The per-cycle byte cap was reached while data was still flowing.
      var hitCycleLimit = false
      var bytesRead = 0
    }

    /// One `read(2)`: the byte count (or -1) and the `errno` that belongs to a -1.
    typealias ReadAttempt = (_ buffer: UnsafeMutableRawBufferPointer) -> (
      count: Int, errnoValue: Int32
    )

    /// Reads until the pipe is empty (`EAGAIN`), reaches EOF, fails, or `maxBytes` were consumed.
    static func drain(
      maxBytes: Int = maximumBytesPerCycle,
      buffer: inout [UInt8],
      read: ReadAttempt,
      consume: (Data) -> Void
    ) -> Outcome {
      var outcome = Outcome()
      while true {
        let attempt = buffer.withUnsafeMutableBytes { read($0) }
        if attempt.count > 0 {
          outcome.receivedBytes = true
          outcome.bytesRead += attempt.count
          consume(Data(buffer[..<attempt.count]))
          if outcome.bytesRead >= maxBytes {
            outcome.hitCycleLimit = true
            break
          }
          continue
        }
        if attempt.count == 0 {
          outcome.reachedEOF = true
          break
        }
        if attempt.errnoValue == EINTR {
          continue
        }
        // EAGAIN / EWOULDBLOCK means "empty for now"; anything else is an unexpected error.
        if attempt.errnoValue != EAGAIN && attempt.errnoValue != EWOULDBLOCK {
          outcome.reachedEOF = true
        }
        break
      }
      return outcome
    }
  }

  /// Reaps the leader's zombie, retrying when a signal interrupts `waitpid`.
  enum TerminalChildReaper {
    struct Result: Equatable {
      /// `waitpid`'s return value: the PID on success, -1 on a real failure.
      var reaped: pid_t
      var errnoValue: Int32
      var status: Int32
    }

    typealias WaitPIDAttempt = (_ pid: pid_t, _ status: inout Int32) -> (
      result: pid_t, errnoValue: Int32
    )

    static func systemWaitPID(_ pid: pid_t, _ status: inout Int32) -> (
      result: pid_t, errnoValue: Int32
    ) {
      let result = waitpid(pid, &status, 0)
      return (result, result < 0 ? errno : 0)
    }

    /// Calls `waitpid` until it succeeds or fails with something other than `EINTR`. A process
    /// that is left unreaped because a signal arrived at the wrong moment would stay a zombie
    /// and would pin its PID for the rest of the session.
    static func reap(pid: pid_t, attempt: WaitPIDAttempt = { systemWaitPID($0, &$1) }) -> Result {
      var status: Int32 = 0
      while true {
        let outcome = attempt(pid, &status)
        if outcome.result < 0 && outcome.errnoValue == EINTR { continue }
        return Result(reaped: outcome.result, errnoValue: outcome.errnoValue, status: status)
      }
    }
  }
#endif
