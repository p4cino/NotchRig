import Foundation

#if canImport(Darwin)
  import Darwin
#else
  import Glibc
#endif

/// Copies messages to a program's standard input.
enum PipeWriter {
  /// Closes `handle` when `input` ends, when the program stops reading, or on cancellation.
  static func start(copying input: AsyncStream<Data>, to handle: FileHandle) -> Task<Void, Never> {
    ignoreBrokenPipe(of: handle)
    let queue = DispatchQueue(label: "dev.notchhub.process-input")
    return Task {
      for await data in input {
        guard await write(data, to: handle, on: queue) else { break }
      }
      queue.async { try? handle.close() }
    }
  }

  /// Writing blocks while the pipe is full, so it must not happen on a cooperative thread.
  private static func write(
    _ data: Data, to handle: FileHandle, on queue: DispatchQueue
  ) async -> Bool {
    await withCheckedContinuation { continuation in
      queue.async {
        do {
          try handle.write(contentsOf: data)
          continuation.resume(returning: true)
        } catch {
          continuation.resume(returning: false)
        }
      }
    }
  }

  /// Without this, writing to a program that has just exited would kill the app with `SIGPIPE`.
  static func ignoreBrokenPipe(of handle: FileHandle) {
    #if canImport(Darwin)
      _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
    #else
      signal(SIGPIPE, SIG_IGN)
    #endif
  }
}
