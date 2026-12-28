#if canImport(Darwin)
  import Darwin
  import Foundation

  /// Event-based waits for the real child processes some tests start, so that no test has to guess
  /// how long a shell needs to write a PID or how long the system needs to reap a killed process.
  ///
  /// Each wait blocks one dispatch thread in `poll(2)` or `kevent(2)`. The 60 s limit only stops a
  /// broken run from hanging: it is never what a passing test waits for.
  enum ChildProcessEvents {
    static let limitMilliseconds: Int32 = 60_000

    /// A FIFO a script writes the PID of its grandchild to (`echo $! > "$path"`). The test holds it
    /// open for reading and writing, so the script's `open` never blocks and the PID is kept
    /// until it is read, whenever the script writes it.
    final class PIDPipe: Sendable {
      let path: String
      private let descriptor: Int32

      init(in directory: URL, named name: String = "grandchild.pid") throws {
        path = directory.appending(path: name).path
        guard mkfifo(path, 0o600) == 0 else {
          throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        descriptor = open(path, O_RDWR)
        guard descriptor >= 0 else {
          throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
      }

      deinit { close(descriptor) }

      /// Blocks the calling thread until the script reports a PID. For a synchronous fake `waitid`.
      func blockingPID() -> pid_t? {
        var polled = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        guard poll(&polled, 1, ChildProcessEvents.limitMilliseconds) > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: 32)
        let count = read(descriptor, &buffer, buffer.count)
        guard count > 0 else { return nil }
        let text = String(decoding: buffer.prefix(count), as: UTF8.self)
        guard let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0 else {
          return nil
        }
        return pid
      }

      /// Suspends until the script reports a PID.
      func reportedPID() async -> pid_t? {
        await withCheckedContinuation { continuation in
          DispatchQueue.global().async {
            continuation.resume(returning: self.blockingPID())
          }
        }
      }
    }

    /// Reports the exit of one process through a kqueue. A zombie counts as exited: the process is
    /// dead, and who reaps it (launchd, for an orphan) is not what a test is about.
    final class ExitWatch: Sendable {
      private let queue: Int32
      private let alreadyGone: Bool

      /// Register it while the process is alive, so its exit cannot be missed. `nil` when no watch
      /// could be set up.
      init?(pid: pid_t) {
        let queue = kqueue()
        guard queue >= 0 else { return nil }
        var change = kevent(
          ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT),
          fflags: UInt32(NOTE_EXIT), data: 0, udata: nil)
        let status = kevent(queue, &change, 1, nil, 0, nil)
        // ESRCH: already gone, which also counts. Anything else is not a usable watch.
        let gone = status == -1 && errno == ESRCH
        guard status == 0 || gone else {
          close(queue)
          return nil
        }
        self.queue = queue
        alreadyGone = gone
      }

      deinit { close(queue) }

      /// Suspends until the process has exited. `false` only if it still runs after the limit.
      func waitForExit() async -> Bool {
        if alreadyGone { return true }
        return await withCheckedContinuation { continuation in
          DispatchQueue.global().async {
            var event = kevent()
            var limit = timespec(
              tv_sec: Int(ChildProcessEvents.limitMilliseconds / 1000), tv_nsec: 0)
            let count = kevent(self.queue, nil, 0, &event, 1, &limit)
            continuation.resume(returning: count == 1 && event.filter == Int16(EVFILT_PROC))
          }
        }
      }
    }
  }
#endif
