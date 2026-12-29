import Foundation
import ProcessSpawn

/// Events produced by a running `mediaremote-adapter` stream subprocess.
public enum MediaRemoteAdapterStreamEvent: Sendable {
  case line(String)
  case exited(status: Int32, stderr: String)
}

/// Abstracts subprocess execution for `MediaRemoteAdapterProvider` so tests can drive it without
/// spawning `perl`.
@MainActor
public protocol MediaRemoteAdapterTransport: AnyObject {
  func startStream(
    configuration: MediaRemoteAdapterConfiguration,
    onEvent: @escaping @MainActor (MediaRemoteAdapterStreamEvent) -> Void
  ) throws

  func runCommand(
    configuration: MediaRemoteAdapterConfiguration,
    arguments: [String]
  ) async throws -> BoundedSubprocess.Result

  func stopAllSynchronously()
}

/// Subprocess-backed transport that runs `/usr/bin/perl` directly with a sanitized environment and
/// synchronous `SIGKILL` shutdown.
@MainActor
public final class ProcessMediaRemoteAdapterTransport: MediaRemoteAdapterTransport {
  private let tracker = SubprocessTracker()
  private var streamProcess: AdapterStreamProcess?
  private var onStreamEvent: (@MainActor (MediaRemoteAdapterStreamEvent) -> Void)?
  private var generation: UInt64 = 0
  private var eventContinuation: AsyncStream<MediaRemoteAdapterStreamEvent>.Continuation?
  private var eventConsumer: Task<Void, Never>?

  /// Commands never wait longer than this; a wedged adapter is killed instead of blocking the queue.
  public static let commandTimeout: TimeInterval = 10
  /// Stream snapshots are full state (`--no-diff`), so under load only the newest are worth keeping.
  static let eventBufferLimit = 4

  public init() {}

  public func startStream(
    configuration: MediaRemoteAdapterConfiguration,
    onEvent: @escaping @MainActor (MediaRemoteAdapterStreamEvent) -> Void
  ) throws {
    streamProcess?.stopSynchronously()
    streamProcess = nil
    tearDownEventPipeline()
    generation &+= 1
    let currentGeneration = generation
    onStreamEvent = onEvent
    tracker.begin()

    // One consumer reads a bounded queue in order, so a chatty adapter can neither reorder events
    // nor grow memory without limit.
    let (events, continuation) = AsyncStream.makeStream(
      of: MediaRemoteAdapterStreamEvent.self,
      bufferingPolicy: .bufferingNewest(Self.eventBufferLimit)
    )
    eventContinuation = continuation
    eventConsumer = Task { @MainActor [weak self] in
      for await event in events {
        guard let self, self.generation == currentGeneration else { return }
        switch event {
        case .line:
          self.onStreamEvent?(event)
        case .exited:
          let handler = self.onStreamEvent
          self.streamProcess = nil
          self.onStreamEvent = nil
          handler?(event)
        }
      }
    }

    do {
      streamProcess = try AdapterStreamProcess.start(
        executable: configuration.perlURL,
        arguments: configuration.streamArguments,
        tracker: tracker,
        environment: CleanProcessEnvironment.make(),
        maxLineBytes: MediaRemoteAdapterStreamDecoder.maximumLineBytes,
        maxErrorBytes: BoundedSubprocess.defaultMaxErrorBytes,
        onLine: { line in
          continuation.yield(.line(line))
        },
        onExit: { status, stderr in
          continuation.yield(.exited(status: status, stderr: stderr))
          continuation.finish()
        }
      )
    } catch {
      onStreamEvent = nil
      tearDownEventPipeline()
      throw error
    }
  }

  public func runCommand(
    configuration: MediaRemoteAdapterConfiguration,
    arguments: [String]
  ) async throws -> BoundedSubprocess.Result {
    try await BoundedSubprocess.run(
      executable: configuration.perlURL,
      arguments: arguments,
      tracker: tracker,
      maxOutputBytes: BoundedSubprocess.defaultMaxOutputBytes,
      maxErrorBytes: BoundedSubprocess.defaultMaxErrorBytes,
      environment: CleanProcessEnvironment.make(),
      timeout: Self.commandTimeout
    )
  }

  private func tearDownEventPipeline() {
    eventContinuation?.finish()
    eventContinuation = nil
    eventConsumer?.cancel()
    eventConsumer = nil
  }

  public func stopAllSynchronously() {
    generation &+= 1
    onStreamEvent = nil
    tearDownEventPipeline()
    streamProcess?.stopSynchronously()
    streamProcess = nil
    tracker.killAllSynchronously()
  }

  isolated deinit {
    stopAllSynchronously()
  }
}
