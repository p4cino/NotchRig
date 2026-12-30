#if os(macOS)
  import AVFoundation
  import Darwin
  import Foundation
  import Synchronization

  /// Local `whisper.cpp` CLI transcriber (`whisper-cli` + user-configured `.bin` model).
  ///
  /// Records 16 kHz mono Int16 PCM via `AVAudioEngine` into a private `0700` temp directory /
  /// `0600` WAV file, runs `whisper-cli` directly via `posix_spawn` (no shell), and deletes the
  /// temp WAV immediately after transcription and in `stop()`.
  final class WhisperCppTranscriber: VoiceTranscriber, Sendable {
    static let maxCaptureDuration: TimeInterval = 30
    static let maxPCMBytes: UInt32 = 30 * WhisperTempFileManager.sampleRate * 2  // 960 KiB

    /// Pure value-type state shared between the real-time audio tap and `@MainActor` teardown.
    private final class PCMWriter: Sendable {
      struct State: Sendable {
        var fd: Int32
        var bytesWritten: UInt32 = 0
        var isClosed = false
      }

      let state: Mutex<State>

      init(fd: Int32) {
        self.state = Mutex(State(fd: fd))
      }

      /// Returns `true` when the byte cap has been reached and recording should finalize.
      func append(_ data: UnsafeRawPointer, count: Int) -> Bool {
        guard count > 0 else { return false }
        return state.withLock { s in
          guard !s.isClosed, s.fd >= 0 else { return false }
          let remaining = Int(WhisperCppTranscriber.maxPCMBytes) - Int(s.bytesWritten)
          guard remaining > 0 else { return true }
          let toWrite = min(count, remaining)
          if WhisperTempFileManager.writeAll(fd: s.fd, buffer: data, count: toWrite) {
            s.bytesWritten &+= UInt32(toWrite)
          }
          return s.bytesWritten >= WhisperCppTranscriber.maxPCMBytes
        }
      }

      func finalizeAndClose() -> UInt32 {
        let (fd, bytes) = state.withLock { s -> (Int32, UInt32) in
          guard !s.isClosed else { return (-1, s.bytesWritten) }
          s.isClosed = true
          let f = s.fd
          s.fd = -1
          return (f, s.bytesWritten)
        }
        if fd >= 0 {
          WhisperTempFileManager.finalizeWAV(fd: fd, pcmByteCount: bytes)
          close(fd)
        }
        return bytes
      }
    }

    @MainActor
    private final class ActiveCapture {
      let wavHandle: WhisperTempFileManager.TempWAVHandle
      let writer: PCMWriter
      var engine: AVAudioEngine?
      var observerTask: Task<Void, Never>?
      var timeoutTask: Task<Void, Never>?
      var isStopped = false
      var isFinished = false
      var continuation: CheckedContinuation<UInt32, any Error>?

      init(wavHandle: WhisperTempFileManager.TempWAVHandle, writer: PCMWriter) {
        self.wavHandle = wavHandle
        self.writer = writer
      }

      func finish(cancelled: Bool, error: (any Error)? = nil) {
        if cancelled || error != nil { isStopped = true }
        let alreadyDone = isFinished
        isFinished = true

        timeoutTask?.cancel()
        timeoutTask = nil
        observerTask?.cancel()
        observerTask = nil

        if let engine {
          engine.inputNode.removeTap(onBus: 0)
          engine.stop()
          self.engine = nil
        }

        let bytes = writer.finalizeAndClose()
        if cancelled || error != nil {
          wavHandle.cleanup()
        }

        guard !alreadyDone, let cont = continuation else { return }
        continuation = nil
        if let error {
          cont.resume(throwing: error)
        } else if cancelled {
          cont.resume(throwing: CancellationError())
        } else {
          cont.resume(returning: bytes)
        }
      }
    }

    private let runner = WhisperProcessRunner()
    @MainActor private var activeCapture: ActiveCapture?
    @MainActor private var activeTempHandle: WhisperTempFileManager.TempWAVHandle?

    func availability(for preferences: VoiceCapturePreferences) -> VoiceTranscriberAvailability {
      let execRaw = preferences.whisperExecutablePath.trimmingCharacters(
        in: .whitespacesAndNewlines)
      let modelRaw = preferences.whisperModelPath.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !execRaw.isEmpty, !modelRaw.isEmpty else {
        return .notConfigured
      }

      let execPath: String
      let modelPath: String
      do {
        execPath = try WhisperArgvBuilder.validatePath(execRaw)
      } catch {
        return .invalidConfiguration(Self.describePathError(error, label: "whisper-cli path"))
      }
      do {
        modelPath = try WhisperArgvBuilder.validateModelPath(modelRaw)
      } catch {
        return .invalidConfiguration(Self.describePathError(error, label: "Model path"))
      }

      do {
        try WhisperTempFileManager.validateRegularFile(path: execPath, requireExecutable: true)
      } catch {
        return .invalidConfiguration(
          Self.describeFileError(error, label: "whisper-cli executable"))
      }
      do {
        try WhisperTempFileManager.validateRegularFile(path: modelPath, requireExecutable: false)
      } catch {
        return .invalidConfiguration(Self.describeFileError(error, label: "Whisper model"))
      }

      return .available
    }

    func transcribe(
      preferences: VoiceCapturePreferences,
      onPartial: @escaping @MainActor @Sendable (String) -> Void,
      onTranscribing: @escaping @MainActor @Sendable () -> Void
    ) async throws -> String {
      switch availability(for: preferences) {
      case .available: break
      case .notConfigured: throw VoiceCaptureError.whisperNotConfigured
      case .invalidConfiguration(let reason): throw VoiceCaptureError.whisperInvalidPath(reason)
      case .modelUnavailable(let locale):
        throw VoiceCaptureError.onDeviceModelUnavailable(locale: locale)
      }

      let (wavHandle, capture) = try await MainActor.run {
        () throws -> (WhisperTempFileManager.TempWAVHandle, ActiveCapture) in
        stop()
        let (handle, fd) = try WhisperTempFileManager.createTempWAV()
        activeTempHandle = handle
        let cap = ActiveCapture(wavHandle: handle, writer: PCMWriter(fd: fd))
        activeCapture = cap
        return (handle, cap)
      }
      defer {
        wavHandle.cleanup()
        Task { @MainActor in
          if activeTempHandle?.wavURL == wavHandle.wavURL { activeTempHandle = nil }
        }
      }

      let pcmBytes: UInt32
      do {
        pcmBytes = try await withTaskCancellationHandler {
          try await withCheckedThrowingContinuation { continuation in
            Task { @MainActor in
              Self.startRecordingOnMain(capture: capture, continuation: continuation)
            }
          }
        } onCancel: {
          Task { @MainActor in
            capture.finish(cancelled: true)
          }
        }
      } catch {
        await MainActor.run {
          capture.finish(cancelled: true)
          if activeCapture === capture { activeCapture = nil }
        }
        throw error
      }

      await MainActor.run {
        if activeCapture === capture { activeCapture = nil }
      }
      guard pcmBytes > 0 else {
        throw VoiceCaptureError.emptyTranscript
      }

      await onTranscribing()

      let argv: [String]
      do {
        argv = try WhisperArgvBuilder.buildArgv(
          executablePath: preferences.whisperExecutablePath,
          modelPath: preferences.whisperModelPath,
          wavPath: wavHandle.wavURL.path,
          language: preferences.language
        )
      } catch {
        throw VoiceCaptureError.whisperInvalidPath(L10n.string("Invalid whisper.cpp path."))
      }

      let output = try await runner.run(argv: argv)
      return try WhisperOutputParser.parse(data: output.stdout)
    }

    @MainActor
    func finishRecording() {
      activeCapture?.finish(cancelled: false)
    }

    @MainActor
    func stop() {
      let capture = activeCapture
      activeCapture = nil
      capture?.finish(cancelled: true)
      runner.killImmediately()
      let handle = activeTempHandle
      activeTempHandle = nil
      handle?.cleanup()
    }

    // MARK: MainActor AVAudioEngine setup with nonisolated static audio tap

    @MainActor
    private static func startRecordingOnMain(
      capture: ActiveCapture,
      continuation: CheckedContinuation<UInt32, any Error>
    ) {
      guard !capture.isStopped, !capture.isFinished else {
        continuation.resume(throwing: CancellationError())
        return
      }
      capture.continuation = continuation

      let engine = AVAudioEngine()
      let inputNode = engine.inputNode
      let inputFormat = inputNode.outputFormat(forBus: 0)
      guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
        capture.finish(
          cancelled: true,
          error: VoiceCaptureError.audioEngineFailed(L10n.string("No active audio input device.")))
        return
      }

      guard
        let targetFormat = AVAudioFormat(
          commonFormat: .pcmFormatInt16,
          sampleRate: Double(WhisperTempFileManager.sampleRate),
          channels: AVAudioChannelCount(WhisperTempFileManager.channels),
          interleaved: true
        ),
        let converter = AVAudioConverter(from: inputFormat, to: targetFormat)
      else {
        capture.finish(
          cancelled: true,
          error: VoiceCaptureError.audioEngineFailed(
            L10n.string("Could not initialize audio converter.")))
        return
      }

      inputNode.installTap(
        onBus: 0,
        bufferSize: 1024,
        format: inputFormat,
        block: Self.makePCMConverterTap(
          inputFormat: inputFormat,
          targetFormat: targetFormat,
          converter: converter,
          writer: capture.writer,
          onCapReached: { [weak capture] in
            Task { @MainActor in
              capture?.finish(cancelled: false)
            }
          }
        )
      )

      // `AVAudioEngine` is not `Sendable` in every SDK, so the notification is matched by identity.
      let engineID = ObjectIdentifier(engine)
      let observerTask = Task { @MainActor in
        for await note in NotificationCenter.default.notifications(
          named: .AVAudioEngineConfigurationChange)
        {
          guard !Task.isCancelled else { return }
          guard let source = note.object as? AVAudioEngine, ObjectIdentifier(source) == engineID
          else { continue }
          capture.finish(cancelled: false)
          return
        }
      }

      let timeoutTask = Task { @MainActor in
        try? await Task.sleep(for: .seconds(maxCaptureDuration))
        guard !Task.isCancelled else { return }
        capture.finish(cancelled: false)
      }

      capture.engine = engine
      capture.observerTask = observerTask
      capture.timeoutTask = timeoutTask

      do {
        engine.prepare()
        try engine.start()
      } catch {
        capture.finish(
          cancelled: true,
          error: VoiceCaptureError.audioEngineFailed(
            L10n.string("Could not start audio input engine.")))
      }
    }

    /// Built outside `@MainActor` so the real-time audio tap closure carries no actor isolation.
    private nonisolated static func makePCMConverterTap(
      inputFormat: AVAudioFormat,
      targetFormat: AVAudioFormat,
      converter: AVAudioConverter,
      writer: PCMWriter,
      onCapReached: @escaping @Sendable () -> Void
    ) -> AVAudioNodeTapBlock {
      let ratio = targetFormat.sampleRate / inputFormat.sampleRate
      return { buffer, _ in
        let outFrames = AVAudioFrameCount(max(1, Double(buffer.frameLength) * ratio + 16))
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outFrames)
        else { return }

        // The input block runs synchronously inside `convert`; some SDKs mark it `@Sendable`, which
        // cannot see that, so the one-shot state and the buffer are exempted from the capture check.
        nonisolated(unsafe) var consumed = false
        nonisolated(unsafe) let input = buffer
        var conversionError: NSError?
        converter.convert(to: outBuffer, error: &conversionError) { _, outStatus in
          if consumed {
            outStatus.pointee = .noDataNow
            return nil
          }
          consumed = true
          outStatus.pointee = .haveData
          return input
        }
        guard conversionError == nil, outBuffer.frameLength > 0,
          let int16Data = outBuffer.int16ChannelData
        else { return }
        let byteCount = Int(outBuffer.frameLength) * MemoryLayout<Int16>.size
        if writer.append(int16Data[0], count: byteCount) {
          onCapReached()
        }
      }
    }

    private nonisolated static func describePathError(_ error: any Error, label: String) -> String {
      switch error as? WhisperArgvBuilder.PathError {
      case .empty: L10n.format("%@ is empty.", label)
      case .notAbsolute: L10n.format("%@ must be an absolute path.", label)
      case .containsUnsafeCharacter: L10n.format("%@ contains invalid characters.", label)
      case .tooLong: L10n.format("%@ is too long.", label)
      case .invalidModelExtension: L10n.format("%@ must end with .bin.", label)
      case nil: L10n.format("%@ is invalid.", label)
      }
    }

    private nonisolated static func describeFileError(_ error: any Error, label: String) -> String {
      switch error as? WhisperTempFileManager.ValidationError {
      case .notFound: L10n.format("%@ was not found.", label)
      case .symlinkRejected:
        L10n.format(
          "%@ is a symbolic link. Provide the resolved real file path (e.g. Homebrew Cellar path).",
          label)
      case .notRegularFile: L10n.format("%@ must be a regular file.", label)
      case .writableByOthers: L10n.format("%@ must not be group- or world-writable.", label)
      case .emptyFile: L10n.format("%@ is empty.", label)
      case .notExecutable: L10n.format("%@ is not executable.", label)
      case nil: L10n.format("%@ is invalid.", label)
      }
    }
  }
#endif
