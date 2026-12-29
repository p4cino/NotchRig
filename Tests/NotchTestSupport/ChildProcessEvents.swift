#if canImport(Darwin)
  import Darwin
  import Foundation

  /// Event-based waits for the real child processes some tests start, so that no test has to guess
  /// how long a shell needs to write a PID or how long the system needs to reap a killed process.
  ///
  /// Each wait blocks one dispatch thread in `kevent(2)`. The 60 s limit only stops a
  /// broken run from hanging: it is never what a passing test waits for.
  public enum ChildProcessEvents {
    public static let limitMilliseconds: Int32 = 60_000

    /// A file a script publishes the PID of its grandchild in, and the test waits for without
    /// polling: the script writes it under a temporary name and renames it
    /// (`shellCommand(reporting:)`), so the final name never holds a partial value, and a kqueue on
    /// the directory, registered before the script starts, reports the rename.
    ///
    /// It is a file and not a FIFO on purpose: a security agent that scans a new FIFO blocks on its
    /// read until its own timeout, and every `exec` on the machine queues behind that scan.
    public final class PIDFile: Sendable {
      public let path: String
      private let temporaryPath: String
      private let directory: Int32
      private let queue: Int32

      public init(in directory: URL, named name: String = "grandchild.pid") throws {
        path = directory.appending(path: name).path
        temporaryPath = path + ".tmp"
        let watched = open(directory.path, O_EVTONLY)
        guard watched >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let queue = kqueue()
        guard queue >= 0 else {
          close(watched)
          throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var change = kevent(
          ident: UInt(watched), filter: Int16(EVFILT_VNODE), flags: UInt16(EV_ADD | EV_CLEAR),
          fflags: UInt32(NOTE_WRITE | NOTE_EXTEND | NOTE_LINK | NOTE_RENAME), data: 0, udata: nil)
        guard kevent(queue, &change, 1, nil, 0, nil) == 0 else {
          let failure = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
          close(queue)
          close(watched)
          throw failure
        }
        self.directory = watched
        self.queue = queue
      }

      deinit {
        close(queue)
        close(directory)
      }

      /// The shell command that publishes `expression` (for example `$!`) as the PID.
      public func shellCommand(reporting expression: String) -> String {
        "echo \(expression) > '\(temporaryPath)' && mv '\(temporaryPath)' '\(path)'"
      }

      private func publishedPID() -> pid_t? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        guard let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0 else {
          return nil
        }
        return pid
      }

      /// Blocks the calling thread until the script publishes a PID. For a synchronous fake
      /// `waitid`. `nil` only after the limit.
      public func blockingPID() -> pid_t? {
        let deadline = ContinuousClock.now + .milliseconds(ChildProcessEvents.limitMilliseconds)
        while true {
          if let pid = publishedPID() { return pid }
          let remaining = ContinuousClock.now.duration(to: deadline)
          guard remaining > .zero else { return nil }
          var event = kevent()
          var limit = timespec(tv_sec: Int(remaining.components.seconds) + 1, tv_nsec: 0)
          _ = kevent(queue, nil, 0, &event, 1, &limit)
        }
      }

      /// Suspends until the script publishes a PID.
      public func reportedPID() async -> pid_t? {
        await withCheckedContinuation { continuation in
          DispatchQueue.global().async {
            continuation.resume(returning: self.blockingPID())
          }
        }
      }
    }

    /// Reports the exit of one process through a kqueue. A zombie counts as exited: the process is
    /// dead, and who reaps it (launchd, for an orphan) is not what a test is about.
    public final class ExitWatch: Sendable {
      private let queue: Int32
      private let alreadyGone: Bool

      /// Register it while the process is alive, so its exit cannot be missed. `nil` when no watch
      /// could be set up.
      public init?(pid: pid_t) {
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
      public func waitForExit() async -> Bool {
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
