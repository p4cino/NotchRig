import Foundation
import Synchronization

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// Hardened direct-argv `ffmpeg` runner with process-group isolation and synchronous `SIGKILL`.
///
/// No shell is ever invoked. Input and output paths are prefixed with `file:` and `-protocol_whitelist file`
/// is set before `-i` so crafted media files cannot make network connections or inject CLI flags.
/// `-format_whitelist` next to it limits the demuxers to the containers the converter accepts, so a
/// playlist or script (`concat`, `hls`, `ffconcat`, ...) saved under a media extension is refused
/// instead of being followed.
public final class FFmpegRunner: Sendable {
  typealias WaitPeekAttempt = FFmpegChildWait.PeekAttempt

  private static let maxCapturedStderrBytes = 8 * 1024
  private static let movDemuxerExtensions: Set<String> = ["mp4", "mov", "m4v", "m4a"]

  /// ffmpeg demuxer names for the input types `ConverterFormat.supportedInputExtensions` hands to
  /// ffmpeg: the QuickTime/MP4 family (`mp4`, `mov`, `m4v`, `m4a`; ffmpeg names that one demuxer
  /// `mov,mp4,m4a,3gp,3g2,mj2`), `wav`, `mp3`, `aac` and `gif`. Playlist and script demuxers
  /// are deliberately absent.
  static let inputFormatWhitelist = "mov,mp4,m4a,3gp,3g2,mj2,wav,mp3,aac,gif"

  private struct ActiveProcess: Sendable {
    var pid: pid_t?
    var isCancelled: Bool = false
    var hasExited: Bool = false
  }

  private let active = Mutex<[UUID: ActiveProcess]>([:])
  private let waitPeek: WaitPeekAttempt

  public init() {
    self.waitPeek = { FFmpegChildWait.systemPeek($0) }
  }

  /// Test seam: replaces the non-reaping `waitid`, so its failures can be scripted.
  init(waitPeek: @escaping WaitPeekAttempt) {
    self.waitPeek = waitPeek
  }

  // MARK: Path validation

  /// Validates a user-configured `ffmpeg` path. Resolves symlinks (supporting Homebrew installs)
  /// and confirms the target is a regular executable file.
  public static func validateExecutable(at rawPath: String?) -> Result<String, ConversionError> {
    guard let trimmed = rawPath?.trimmingCharacters(in: .whitespacesAndNewlines),
      !trimmed.isEmpty
    else {
      return .failure(.invalidFFmpegPath("No ffmpeg path is configured."))
    }
    guard !trimmed.utf8.contains(0) else {
      return .failure(.invalidFFmpegPath("Path contains invalid characters."))
    }
    guard trimmed.hasPrefix("/") else {
      return .failure(.invalidFFmpegPath("Path must be absolute."))
    }

    guard let resolvedCString = realpath(trimmed, nil) else {
      return .failure(.invalidFFmpegPath("File does not exist."))
    }
    defer { free(resolvedCString) }
    let resolved = String(cString: resolvedCString)

    var info = stat()
    guard stat(resolved, &info) == 0 else {
      return .failure(.invalidFFmpegPath("File cannot be inspected."))
    }
    guard (info.st_mode & S_IFMT) == S_IFREG else {
      return .failure(.invalidFFmpegPath("Path is not a regular executable file."))
    }
    guard access(resolved, X_OK) == 0 else {
      return .failure(.invalidFFmpegPath("File is not executable."))
    }
    return .success(resolved)
  }

  // MARK: Argv construction

  /// Builds a direct argv array for `ffmpeg` without invoking any shell.
  public static func buildArguments(
    input: URL,
    to format: ConverterOutputFormat,
    output: URL
  ) throws -> [String] {
    let inputPath = input.path
    let outputPath = output.path
    guard inputPath.hasPrefix("/"), !inputPath.utf8.contains(0),
      outputPath.hasPrefix("/"), !outputPath.utf8.contains(0)
    else {
      throw ConversionError.conversionFailed("Invalid input or output path for ffmpeg.")
    }

    var args: [String] = [
      "-nostdin",
      "-n",
      "-loglevel", "error",
      "-protocol_whitelist", "file",
      "-format_whitelist", inputFormatWhitelist,
    ]

    if movDemuxerExtensions.contains(input.pathExtension.lowercased()) {
      args += ["-enable_drefs", "0"]
    }

    // Prefixing with `file:` prevents protocol parsing and leading-dash flag injection.
    args += ["-i", "file:\(inputPath)"]

    switch format {
    case .mp3:
      args += ["-vn", "-c:a", "libmp3lame", "-q:a", "2", "-f", "mp3"]
    case .m4a:
      args += ["-vn", "-c:a", "aac", "-b:a", "192k", "-f", "ipod"]
    case .mp4:
      args += [
        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-movflags", "+faststart", "-c:a", "aac", "-f",
        "mp4",
      ]
    case .gif:
      args += [
        "-vf", "fps=12,scale='min(640,iw)':-1:flags=lanczos", "-loop", "0", "-f", "gif",
      ]
    default:
      throw ConversionError.unsupportedConversion(
        from: input.pathExtension.lowercased(), to: format)
    }

    args.append("file:\(outputPath)")
    return args
  }

  // MARK: Execution & cancellation

  /// Runs a validated `ffmpeg` executable with direct argv.
  public func runConversion(
    executable: String,
    input: URL,
    to format: ConverterOutputFormat,
    output: URL
  ) async throws {
    let arguments = try Self.buildArguments(input: input, to: format, output: output)
    let result = try await runProcess(executable: executable, arguments: arguments)
    if result.exitCode != 0 {
      throw ConversionError.ffmpegFailed(exitCode: result.exitCode, detail: result.stderr)
    }
  }

  /// Synchronously kills every active process group managed by this runner with `SIGKILL`.
  public func cancelAll() {
    active.withLock { table in
      for key in table.keys {
        guard var entry = table[key] else { continue }
        entry.isCancelled = true
        if let pid = entry.pid, pid > 0, !entry.hasExited {
          kill(-pid, SIGKILL)
        }
        table[key] = entry
      }
    }
  }

  /// Spawns an arbitrary executable in its own process group with minimal environment.
  /// Exposed internally so tests can verify real process-group `SIGKILL` cancellation.
  func runProcess(executable: String, arguments: [String]) async throws -> (
    exitCode: Int32, stderr: String
  ) {
    let token = UUID()
    active.withLock { table in
      table[token] = ActiveProcess()
    }

    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let runner = self
        let thread = Thread {
          do {
            let outcome = try runner.spawnAndWait(
              token: token,
              executable: executable,
              arguments: arguments
            )
            continuation.resume(returning: outcome)
          } catch {
            continuation.resume(throwing: error)
          }
        }
        thread.name = "dev.notchhub.file-converter.process"
        thread.start()
      }
    } onCancel: {
      self.cancel(token: token)
    }
  }

  private func cancel(token: UUID) {
    active.withLock { table in
      guard var entry = table[token] else { return }
      entry.isCancelled = true
      if let pid = entry.pid, pid > 0, !entry.hasExited {
        kill(-pid, SIGKILL)
      }
      table[token] = entry
    }
  }

  private func spawnAndWait(
    token: UUID,
    executable: String,
    arguments: [String]
  ) throws -> (exitCode: Int32, stderr: String) {
    defer {
      active.withLock { $0[token] = nil }
    }

    var stderrPipe: [Int32] = [-1, -1]
    guard pipe(&stderrPipe) == 0 else {
      throw ConversionError.conversionFailed("Could not create stderr pipe.")
    }
    let readFD = stderrPipe[0]
    let writeFD = stderrPipe[1]
    // `pipe2(O_CLOEXEC)` does not exist on Darwin, so this cannot be atomic: for a moment another
    // thread that forks could inherit the pipe. On Darwin, `POSIX_SPAWN_CLOEXEC_DEFAULT` below
    // closes that gap for every child this runner starts (it gets only the descriptors the file
    // actions name), and a macOS test proves that an inheritable descriptor of this process does
    // not leak. The Glibc branch does not set that flag, so there the narrowed window remains.
    for descriptor in [readFD, writeFD] {
      _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
    }

    var fileActions: posix_spawn_file_actions_t? = Self.makeFileActions()
    posix_spawn_file_actions_init(&fileActions)
    defer { posix_spawn_file_actions_destroy(&fileActions) }

    posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&fileActions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
    posix_spawn_file_actions_adddup2(&fileActions, writeFD, STDERR_FILENO)
    posix_spawn_file_actions_addclose(&fileActions, readFD)
    posix_spawn_file_actions_addclose(&fileActions, writeFD)

    var attr: posix_spawnattr_t? = Self.makeSpawnAttr()
    posix_spawnattr_init(&attr)
    defer { posix_spawnattr_destroy(&attr) }

    #if canImport(Darwin)
      var flags: Int16 = Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)
    #else
      var flags: Int16 = Int16(POSIX_SPAWN_SETPGROUP)
    #endif
    posix_spawnattr_setflags(&attr, flags)
    posix_spawnattr_setpgroup(&attr, 0)

    let argvStrings = [executable] + arguments
    let envStrings = ["LC_ALL=C.UTF-8"]

    let argvPointers: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) } + [nil]
    let envPointers: [UnsafeMutablePointer<CChar>?] = envStrings.map { strdup($0) } + [nil]
    defer {
      for ptr in argvPointers { free(ptr) }
      for ptr in envPointers { free(ptr) }
    }

    // Check cancellation right before spawning and store PID under lock to eliminate races.
    let spawnResult: Result<pid_t, any Error> = active.withLock { table in
      if table[token]?.isCancelled == true {
        close(readFD)
        close(writeFD)
        return .failure(CancellationError())
      }

      var pid: pid_t = 0
      let rc = posix_spawn(&pid, executable, &fileActions, &attr, argvPointers, envPointers)
      if rc != 0 {
        close(readFD)
        close(writeFD)
        return .failure(
          ConversionError.conversionFailed("Failed to launch process (errno \(rc))."))
      }

      table[token]?.pid = pid
      if table[token]?.isCancelled == true {
        kill(-pid, SIGKILL)
      }
      return .success(pid)
    }

    let pid = try spawnResult.get()
    // Parent closes write end immediately so read() receives EOF when child exits.
    close(writeFD)

    // Drain stderr completely while capping retained bytes to avoid deadlocking on a full pipe.
    let capturedStderr = Self.drainPipe(fd: readFD, maxBytes: Self.maxCapturedStderrBytes)
    close(readFD)

    // Wait without reaping first so cancelAll() cannot signal a reused PID/PGID.
    // Only EINTR is retried; every other failure is handled explicitly below.
    let peek = FFmpegChildWait.waitForExitWithoutReaping(pid: pid, peek: waitPeek)
    var waitErrno: Int32?
    switch peek {
    case .exited:
      break
    case .childUnavailable:
      // ECHILD: reaped elsewhere and the PID may be reused, so never signal it (neither from here
      // nor from a concurrent cancel: mark it exited first) and do not wait on it either.
      waitErrno = ECHILD
      active.withLock { $0[token]?.hasExited = true }
    case .failed(let errnoValue):
      // The wait failed but ffmpeg may still be running, and the blocking `waitpid` below would
      // then sit on it. Kill its group (nothing has reaped it, so the PID is still ours) so the
      // wait returns, and report the failure.
      waitErrno = errnoValue
      active.withLock { table in
        if table[token]?.hasExited == false { kill(-pid, SIGKILL) }
      }
    }

    let wasCancelled = active.withLock { table -> Bool in
      table[token]?.hasExited = true
      return table[token]?.isCancelled == true
    }

    var rawStatus: Int32 = 0
    var reapedPID: pid_t = -1
    if waitErrno != ECHILD {
      while true {
        reapedPID = waitpid(pid, &rawStatus, 0)
        if reapedPID >= 0 || errno != EINTR { break }
      }
    }

    if wasCancelled {
      throw CancellationError()
    }
    if let waitErrno {
      throw ConversionError.conversionFailed(
        "Could not wait for ffmpeg to finish (errno \(waitErrno)).")
    }
    if reapedPID != pid {
      throw ConversionError.conversionFailed("Could not collect the ffmpeg exit status.")
    }

    let exitCode = Self.decodeExitCode(rawStatus)
    return (exitCode, capturedStderr.trimmingCharacters(in: .whitespacesAndNewlines))
  }

  private static func drainPipe(fd: Int32, maxBytes: Int) -> String {
    var retained = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
      let count = buffer.withUnsafeMutableBytes { raw -> Int in
        guard let base = raw.baseAddress else { return -1 }
        return read(fd, base, raw.count)
      }
      if count < 0 {
        if errno == EINTR { continue }
        break
      }
      if count == 0 { break }
      let remaining = maxBytes - retained.count
      if remaining > 0 {
        retained.append(contentsOf: buffer[0..<min(count, remaining)])
      }
    }
    return String(decoding: retained, as: UTF8.self)
  }

  private static func decodeExitCode(_ status: Int32) -> Int32 {
    let signal = status & 0x7F
    if signal == 0 {
      return (status >> 8) & 0xFF
    }
    return 128 + signal
  }

  private static func makeFileActions() -> posix_spawn_file_actions_t? {
    #if canImport(Darwin)
      return nil
    #else
      return posix_spawn_file_actions_t()
    #endif
  }

  private static func makeSpawnAttr() -> posix_spawnattr_t? {
    #if canImport(Darwin)
      return nil
    #else
      return posix_spawnattr_t()
    #endif
  }
}

/// The non-reaping wait that `FFmpegRunner` performs before it reaps (`waitid` with `WNOWAIT`),
/// with the system call injected so tests can script its failures.
enum FFmpegChildWait {
  enum PeekResult: Equatable {
    /// The child has exited and is still an unreaped zombie, so its PID cannot be reused yet.
    case exited
    /// `ECHILD`: the child is not ours to wait for any more; its PID may belong to someone else.
    case childUnavailable
    /// Any other failure (`EINVAL`, ...). The child may still be running.
    case failed(errnoValue: Int32)
  }

  /// One `waitid(P_PID, pid, ..., WEXITED | WNOWAIT)`: its return value and the `errno` that
  /// belongs to a -1.
  typealias PeekAttempt = @Sendable (_ pid: pid_t) -> (result: Int32, errnoValue: Int32)

  static func systemPeek(_ pid: pid_t) -> (result: Int32, errnoValue: Int32) {
    var info = siginfo_t()
    let result = waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT)
    return (result, result == 0 ? 0 : errno)
  }

  /// Retries only on `EINTR`; every other error ends the wait and is returned to the caller.
  static func waitForExitWithoutReaping(
    pid: pid_t,
    peek: PeekAttempt = { systemPeek($0) }
  ) -> PeekResult {
    while true {
      let attempt = peek(pid)
      if attempt.result == 0 { return .exited }
      switch attempt.errnoValue {
      case EINTR: continue
      case ECHILD: return .childUnavailable
      default: return .failed(errnoValue: attempt.errnoValue)
      }
    }
  }
}
