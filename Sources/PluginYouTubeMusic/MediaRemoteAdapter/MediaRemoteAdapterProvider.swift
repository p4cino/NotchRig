import Foundation
import NotchPluginSDK
import PluginMediaCore
import ProcessSpawn

/// Optional fallback `MediaProvider` backed by a user-configured `ungive/mediaremote-adapter`
/// script and framework pair.
@MainActor
public final class MediaRemoteAdapterProvider: MediaProvider {
  public static let defaultSource = MediaSource(
    id: MediaSource.ID("mediaremote-adapter"),
    name: "Now Playing",
    systemImage: "waveform.circle"
  )

  public var source: MediaSource { Self.defaultSource }
  public private(set) var status = MediaRemoteAdapterStatus.disabled
  public var onStatusChange: (@MainActor (MediaRemoteAdapterStatus) -> Void)?

  private let context: PluginContext
  private let transport: any MediaRemoteAdapterTransport
  private let clock: MediaClock
  private let perlPath: String
  private let fileManager: FileManager
  private let ignoredBundleIdentifiers: @MainActor () -> Set<String>

  private var scriptPath: String
  private var frameworkPath: String
  private var configuration: MediaRemoteAdapterConfiguration?
  private var decoder = MediaRemoteAdapterStreamDecoder()
  private var state = MediaProviderState.notRunning
  private var onChange: (@MainActor (MediaProviderState) -> Void)?
  private var isStarted = false
  private var isStreamRunning = false

  public init(
    context: PluginContext,
    transport: any MediaRemoteAdapterTransport = ProcessMediaRemoteAdapterTransport(),
    clock: MediaClock = .system,
    scriptPath: String = "",
    frameworkPath: String = "",
    perlPath: String = MediaRemoteAdapterConfiguration.defaultPerlPath,
    fileManager: FileManager = .default,
    ignoredBundleIdentifiers: @escaping @MainActor () -> Set<String> = { [] },
    onStatusChange: (@MainActor (MediaRemoteAdapterStatus) -> Void)? = nil
  ) {
    self.context = context
    self.transport = transport
    self.clock = clock
    self.scriptPath = scriptPath
    self.frameworkPath = frameworkPath
    self.perlPath = perlPath
    self.fileManager = fileManager
    self.ignoredBundleIdentifiers = ignoredBundleIdentifiers
    self.onStatusChange = onStatusChange
  }

  // MARK: Lifecycle

  public func start(onChange: @escaping @MainActor (MediaProviderState) -> Void) {
    transport.stopAllSynchronously()
    isStreamRunning = false
    isStarted = true
    self.onChange = onChange
    decoder.reset()

    switch validateCurrentConfiguration() {
    case .success(let config):
      configuration = config
      do {
        try startStream(with: config)
        state = .idle
        onChange(.idle)
      } catch {
        isStreamRunning = false
        updateStatus(.failed(Self.errorDescription(for: error)))
        state = .notRunning
        onChange(.notRunning)
      }
    case .failure(let error):
      configuration = nil
      updateStatus(Self.status(for: error))
      state = .notRunning
      onChange(.notRunning)
    }
  }

  public func stop() {
    isStarted = false
    isStreamRunning = false
    onChange = nil
    transport.stopAllSynchronously()
    decoder.reset()
    configuration = nil
    state = .notRunning
    updateStatus(.disabled)
  }

  public func reconfigure(scriptPath: String, frameworkPath: String) {
    self.scriptPath = scriptPath
    self.frameworkPath = frameworkPath
    transport.stopAllSynchronously()
    isStreamRunning = false
    decoder.reset()

    guard isStarted else {
      configuration = nil
      return
    }

    switch validateCurrentConfiguration() {
    case .success(let config):
      configuration = config
      do {
        try startStream(with: config)
        emit(.idle)
      } catch {
        isStreamRunning = false
        updateStatus(.failed(Self.errorDescription(for: error)))
        emit(.notRunning)
      }
    case .failure(let error):
      configuration = nil
      updateStatus(Self.status(for: error))
      emit(.notRunning)
    }
  }

  public func refresh() {
    guard isStarted, !isStreamRunning, let configuration else { return }
    decoder.reset()
    do {
      try startStream(with: configuration)
      emit(.idle)
    } catch {
      isStreamRunning = false
      updateStatus(.failed(Self.errorDescription(for: error)))
      emit(.notRunning)
    }
  }

  public func send(_ command: PlaybackCommand) async throws {
    guard let configuration else {
      throw MediaError.playerNotInstalled
    }
    guard isStarted, state.snapshot != nil else {
      throw MediaError.playerNotRunning
    }
    try Task.checkCancellation()

    let previousState = state
    let predictedState = predictEffect(of: command)
    do {
      let result = try await transport.runCommand(
        configuration: configuration,
        arguments: configuration.commandArguments(for: command)
      )
      guard result.status == 0 else {
        let trimmed = result.errorOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        let message =
          trimmed.isEmpty
          ? L10n.format("Command exited with status %d.", result.status) : trimmed
        throw MediaError.commandFailed(message)
      }
    } catch {
      if !(error is CancellationError),
        let predictedState,
        isStarted,
        isStreamRunning,
        state == predictedState
      {
        emit(previousState)
      }
      throw error
    }
  }

  // MARK: Internals

  private func validateCurrentConfiguration()
    -> Result<MediaRemoteAdapterConfiguration, MediaRemoteAdapterValidationError>
  {
    MediaRemoteAdapterConfiguration.validate(
      scriptPath: scriptPath,
      frameworkPath: frameworkPath,
      perlPath: perlPath,
      fileManager: fileManager
    )
  }

  private func startStream(with configuration: MediaRemoteAdapterConfiguration) throws {
    try transport.startStream(configuration: configuration) { [weak self] event in
      self?.handleStreamEvent(event)
    }
    isStreamRunning = true
    updateStatus(.waitingForMedia)
  }

  private func handleStreamEvent(_ event: MediaRemoteAdapterStreamEvent) {
    guard isStarted else { return }
    switch event {
    case .line(let line):
      handleDecodedLine(decoder.decodeLine(line))
    case .exited(let statusCode, let stderr):
      isStreamRunning = false
      decoder.reset()
      let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
      let reason =
        trimmed.isEmpty
        ? L10n.format("Exited with status %d.", statusCode) : trimmed
      updateStatus(.failed(reason))
      emit(.notRunning)
    }
  }

  private func handleDecodedLine(_ result: MediaRemoteAdapterDecodeResult) {
    switch result {
    case .malformed:
      return
    case .empty:
      updateStatus(.waitingForMedia)
      emit(.idle)
    case .payload(let payload):
      if let bundleIdentifier = payload.bundleIdentifier,
        ignoredBundleIdentifiers().contains(bundleIdentifier)
      {
        updateStatus(.waitingForMedia)
        emit(.idle)
        return
      }
      guard
        let snapshot = MediaRemoteAdapterStreamDecoder.snapshot(
          from: payload,
          source: source.id,
          fallbackNow: clock.now()
        )
      else {
        updateStatus(.waitingForMedia)
        emit(.idle)
        return
      }
      updateStatus(.active(payload.bundleIdentifier ?? L10n.string("Media")))
      emit(.loaded(snapshot))
    }
  }

  @discardableResult
  private func predictEffect(of command: PlaybackCommand) -> MediaProviderState? {
    guard var snapshot = state.snapshot else { return nil }
    switch command {
    case .play:
      snapshot.setPlaying(true, at: clock.now())
    case .pause:
      snapshot.setPlaying(false, at: clock.now())
    case .seek(let elapsed):
      snapshot.seek(to: elapsed, at: clock.now())
    case .next, .previous:
      return nil
    }
    let predicted = MediaProviderState.loaded(snapshot)
    emit(predicted)
    return predicted
  }

  private func emit(_ newState: MediaProviderState) {
    guard newState != state else { return }
    state = newState
    onChange?(newState)
  }

  private func updateStatus(_ newStatus: MediaRemoteAdapterStatus) {
    guard newStatus != status else { return }
    status = newStatus
    onStatusChange?(newStatus)
  }

  private static func status(
    for error: MediaRemoteAdapterValidationError
  ) -> MediaRemoteAdapterStatus {
    switch error {
    case .notConfigured:
      .notConfigured
    case .invalidPerl, .invalidScript, .invalidFramework:
      .invalidConfiguration(error.message)
    }
  }

  private static func errorDescription(for error: any Error) -> String {
    if let subprocessError = error as? SubprocessError {
      switch subprocessError {
      case .trackerStopped:
        return L10n.string("Adapter stopped.")
      case .launchFailed(let message), .outputLimitExceeded(let message):
        return message
      case .timedOut:
        return L10n.string("Adapter command timed out.")
      }
    }
    return error.localizedDescription
  }
}
