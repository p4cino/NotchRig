import Foundation
import ProcessSpawn
import Testing

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

@Suite("ProcessGroupSpawn")
struct ProcessSpawnTests {
  @Test("Direct argv spawning performs zero shell expansion")
  func directArgvNoShellExpansion() throws {
    let stdoutPipe = try ProcessGroupSpawn.makePipe()
    defer { stdoutPipe.closeRead() }

    let literal = "$(echo nope)"
    let pid = try ProcessGroupSpawn.spawn(
      executablePath: "/bin/echo",
      arguments: [literal],
      environment: ["LC_ALL=C.UTF-8"],
      stdoutFD: stdoutPipe.writeFD,
      stdinDevNull: true,
      stderrDevNull: true,
      closeFDs: [stdoutPipe.readFD, stdoutPipe.writeFD]
    )
    stdoutPipe.closeWrite()

    let data = Self.readAll(fd: stdoutPipe.readFD)
    let exitCode = ProcessGroupSpawn.waitForExitAndKillGroup(pid: pid)
    #expect(exitCode == 0)
    #expect(String(decoding: data, as: UTF8.self) == "\(literal)\n")
  }

  @Test("waitForExitAndKillGroup terminates orphaned grandchildren in the process group")
  func waitForExitAndKillGroupTerminatesGrandchild() throws {
    let stdoutPipe = try ProcessGroupSpawn.makePipe()
    defer { stdoutPipe.closeRead() }

    let script = "sleep 30 >/dev/null 2>&1 & echo $!; exit 0"
    let pid = try ProcessGroupSpawn.spawn(
      executablePath: "/bin/sh",
      arguments: ["-c", script],
      environment: ["LC_ALL=C.UTF-8", "PATH=/bin:/usr/bin"],
      stdoutFD: stdoutPipe.writeFD,
      stdinDevNull: true,
      stderrDevNull: true,
      closeFDs: [stdoutPipe.readFD, stdoutPipe.writeFD]
    )
    stdoutPipe.closeWrite()

    let data = Self.readAll(fd: stdoutPipe.readFD)
    let exitCode = ProcessGroupSpawn.waitForExitAndKillGroup(pid: pid)
    #expect(exitCode == 0)

    let rawPID = String(decoding: data, as: UTF8.self).trimmingCharacters(
      in: .whitespacesAndNewlines)
    let grandchildPID = try #require(pid_t(rawPID))

    // Give the kernel a brief moment to deliver SIGKILL to the grandchild.
    var alive = true
    for _ in 0..<20 {
      if kill(grandchildPID, 0) != 0 && errno == ESRCH {
        alive = false
        break
      }
      usleep(25_000)
    }
    if alive {
      kill(grandchildPID, SIGKILL)
    }
    #expect(!alive)
  }

  @Test("workingDirectory changes child cwd via posix_spawn_file_actions_addchdir")
  func workingDirectoryChdir() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("notch-spawn-cwd-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let stdoutPipe = try ProcessGroupSpawn.makePipe()
    defer { stdoutPipe.closeRead() }

    let pid = try ProcessGroupSpawn.spawn(
      executablePath: "/bin/pwd",
      arguments: [],
      environment: ["LC_ALL=C.UTF-8"],
      workingDirectory: tempDir.path,
      stdoutFD: stdoutPipe.writeFD,
      stdinDevNull: true,
      stderrDevNull: true,
      closeFDs: [stdoutPipe.readFD, stdoutPipe.writeFD]
    )
    stdoutPipe.closeWrite()

    let data = Self.readAll(fd: stdoutPipe.readFD)
    let exitCode = ProcessGroupSpawn.waitForExitAndKillGroup(pid: pid)
    #expect(exitCode == 0)

    let actual = String(decoding: data, as: UTF8.self).trimmingCharacters(
      in: .whitespacesAndNewlines)
    let expectedCanonical = Self.resolveRealPath(tempDir.path) ?? tempDir.path
    let actualCanonical = Self.resolveRealPath(actual) ?? actual
    #expect(actualCanonical == expectedCanonical)
  }

  @Test("makePipe sets FD_CLOEXEC and spawned children do not inherit unrelated descriptors")
  func closeOnExecVerification() throws {
    let pipePair = try ProcessGroupSpawn.makePipe()
    defer { pipePair.closeBoth() }

    let readFlags = fcntl(pipePair.readFD, F_GETFD)
    let writeFlags = fcntl(pipePair.writeFD, F_GETFD)
    #expect(readFlags >= 0 && (readFlags & FD_CLOEXEC) != 0)
    #expect(writeFlags >= 0 && (writeFlags & FD_CLOEXEC) != 0)

    #if canImport(Darwin)
      // Open an intentionally inheritable descriptor (no O_CLOEXEC) in the parent.
      let leakedFD = open("/dev/null", O_RDONLY)
      try #require(leakedFD >= 0)
      defer { close(leakedFD) }

      let stdoutPipe = try ProcessGroupSpawn.makePipe()
      defer { stdoutPipe.closeRead() }

      let script = "if [ -e /dev/fd/\(leakedFD) ]; then echo LEAKED; else echo CLOSED; fi"
      let pid = try ProcessGroupSpawn.spawn(
        executablePath: "/bin/sh",
        arguments: ["-c", script],
        environment: ["LC_ALL=C.UTF-8", "PATH=/bin:/usr/bin"],
        stdoutFD: stdoutPipe.writeFD,
        stdinDevNull: true,
        stderrDevNull: true,
        closeFDs: [stdoutPipe.readFD, stdoutPipe.writeFD]
      )
      stdoutPipe.closeWrite()

      let data = Self.readAll(fd: stdoutPipe.readFD)
      let exitCode = ProcessGroupSpawn.waitForExitAndKillGroup(pid: pid)
      #expect(exitCode == 0)
      let output = String(decoding: data, as: UTF8.self).trimmingCharacters(
        in: .whitespacesAndNewlines)
      #expect(output == "CLOSED")
    #endif
  }

  @Test("Spawning a missing executable throws ProcessSpawnError.spawnFailed(ENOENT)")
  func missingExecutableReportsError() {
    let missingPath = "/nonexistent/notchhub-missing-binary-\(UUID().uuidString)"
    do {
      _ = try ProcessGroupSpawn.spawn(
        executablePath: missingPath,
        arguments: [],
        environment: ["LC_ALL=C.UTF-8"],
        stdinDevNull: true,
        stdoutDevNull: true,
        stderrDevNull: true
      )
      Issue.record("Expected ProcessSpawnError.spawnFailed for missing executable")
    } catch ProcessSpawnError.spawnFailed(let errnoCode) {
      #expect(errnoCode == ENOENT)
    } catch {
      Issue.record("Unexpected error: \(error)")
    }
  }

  @Test("tryWaitNoHang returns nil while running and exit code once exited")
  func tryWaitNoHangLifecycle() throws {
    let pid = try ProcessGroupSpawn.spawn(
      executablePath: "/bin/sleep",
      arguments: ["0.2"],
      environment: ["LC_ALL=C.UTF-8"],
      stdinDevNull: true,
      stdoutDevNull: true,
      stderrDevNull: true
    )

    #expect(ProcessGroupSpawn.tryWaitNoHang(pid: pid) == nil)

    var exitCode: Int32?
    for _ in 0..<40 {
      if let code = ProcessGroupSpawn.tryWaitNoHang(pid: pid) {
        exitCode = code
        break
      }
      usleep(25_000)
    }
    #expect(exitCode == 0)
  }

  private static func readAll(fd: Int32) -> Data {
    var result = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
      let count = buffer.withUnsafeMutableBytes { raw -> Int in
        guard let base = raw.baseAddress else { return -1 }
        return read(fd, base, raw.count)
      }
      if count > 0 {
        result.append(contentsOf: buffer[0..<count])
      } else if count == 0 {
        break
      } else if errno != EINTR {
        break
      }
    }
    return result
  }

  private static func resolveRealPath(_ path: String) -> String? {
    path.withCString { ptr -> String? in
      guard let raw = realpath(ptr, nil) else { return nil }
      defer { free(raw) }
      return String(cString: raw)
    }
  }
}
