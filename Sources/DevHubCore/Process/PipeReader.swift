import Foundation

#if canImport(Darwin)
  import Darwin
#else
  import Glibc
#endif

/// Reads a program's output and error output as they arrive, on a thread of its own.
///
/// `FileHandle.readabilityHandler` and `DispatchIO` would need no thread, but the event loop below
/// them loses data and crashes on Linux when many descriptors come and go. The thread sleeps in
/// `poll` and exists only while the program runs.
struct PipeReader: Sendable {
  enum Source: Sendable {
    case output
    case error
  }

  enum Event: Sendable {
    case data(Data, Source)
    case endOfFile(Source)
  }

  /// Interrupts `poll`. Both ends stay open as long as this value, so writing cannot fail.
  private let wakeReader: FileHandle
  private let wakeWriter: FileHandle

  init(
    output: FileHandle, errorOutput: FileHandle, onEvent: @escaping @Sendable (Event) -> Void
  ) {
    let wake = Pipe()
    wakeReader = wake.fileHandleForReading
    wakeWriter = wake.fileHandleForWriting
    PipeWriter.ignoreBrokenPipe(of: wakeWriter)
    let thread = Thread { [wakeReader] in
      Self.read([(output, .output), (errorOutput, .error)], until: wakeReader, onEvent)
    }
    thread.name = "dev.notchhub.process-output"
    thread.start()
  }

  /// Ends the thread even if another process still holds a pipe open.
  func stop() {
    withExtendedLifetime(wakeReader) {
      try? wakeWriter.write(contentsOf: Data([0]))
    }
  }

  private static func read(
    _ pipes: [(handle: FileHandle, source: Source)], until wake: FileHandle,
    _ onEvent: (Event) -> Void
  ) {
    var pipes = pipes
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while !pipes.isEmpty {
      var descriptors = (pipes.map(\.handle) + [wake]).map {
        pollfd(fd: $0.fileDescriptor, events: Int16(POLLIN), revents: 0)
      }
      guard poll(&descriptors, nfds_t(descriptors.count), -1) >= 0 else {
        if errno == EINTR { continue }
        break
      }
      if descriptors.last?.revents != 0 { return }
      for (pipe, descriptor) in zip(pipes, descriptors) where descriptor.revents != 0 {
        let count = Self.read(descriptor.fd, into: &buffer)
        if count > 0 {
          onEvent(.data(Data(buffer[..<count]), pipe.source))
        } else {
          pipes.removeAll { $0.source == pipe.source }
          onEvent(.endOfFile(pipe.source))
        }
      }
    }
    for pipe in pipes { onEvent(.endOfFile(pipe.source)) }
  }

  private static func read(_ descriptor: Int32, into buffer: inout [UInt8]) -> Int {
    while true {
      let count = buffer.withUnsafeMutableBytes { bytes in
        #if canImport(Darwin)
          Darwin.read(descriptor, bytes.baseAddress, bytes.count)
        #else
          Glibc.read(descriptor, bytes.baseAddress, bytes.count)
        #endif
      }
      if count < 0, errno == EINTR { continue }
      return count
    }
  }
}
