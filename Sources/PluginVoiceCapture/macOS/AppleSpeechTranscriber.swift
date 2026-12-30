#if os(macOS)
  import AVFoundation
  import Foundation
  import Speech
  import Synchronization

  /// Strictly offline Apple `Speech` transcriber.
  ///
  /// Enforces `supportsOnDeviceRecognition == true` AND `request.requiresOnDeviceRecognition = true`
  /// unconditionally so audio never leaves the Mac. Missing on-device models fail gracefully with
  /// no network fallback.
  final class AppleSpeechTranscriber: VoiceTranscriber, Sendable {
    static let maxCaptureDuration: TimeInterval = 30

    @MainActor
    private final class ActiveSession {
      var engine: AVAudioEngine?
      var request: SFSpeechAudioBufferRecognitionRequest?
      var task: SFSpeechRecognitionTask?
      var observerTask: Task<Void, Never>?
      var timeoutTask: Task<Void, Never>?
      var isStopped = false
      var latestTranscript = ""
      let resumeOnce = Mutex(false)
      var continuation: CheckedContinuation<String, any Error>?

      func finishRecording() {
        guard !isStopped else { return }
        request?.endAudio()
      }

      func stopEngineOnly() {
        observerTask?.cancel()
        observerTask = nil
        if let engine {
          engine.inputNode.removeTap(onBus: 0)
          engine.stop()
          self.engine = nil
        }
      }

      func resolve(_ result: Result<String, any Error>) {
        let shouldResume = resumeOnce.withLock { done -> Bool in
          if done { return false }
          done = true
          return true
        }
        guard shouldResume else { return }
        timeoutTask?.cancel()
        timeoutTask = nil
        let cont = continuation
        continuation = nil
        stopEngineOnly()
        cont?.resume(with: result)
      }

      func stop() {
        isStopped = true
        timeoutTask?.cancel()
        timeoutTask = nil
        stopEngineOnly()
        request?.endAudio()
        request = nil
        task?.cancel()
        task = nil
        let shouldResume = resumeOnce.withLock { done -> Bool in
          if done { return false }
          done = true
          return true
        }
        if shouldResume {
          let cont = continuation
          continuation = nil
          cont?.resume(throwing: CancellationError())
        }
      }
    }

    @MainActor private var activeSession: ActiveSession?

    func availability(for preferences: VoiceCapturePreferences) -> VoiceTranscriberAvailability {
      let localeID = preferences.language.resolvedLocaleIdentifier(
        preferredLanguages: Locale.preferredLanguages)
      guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeID)) else {
        return .modelUnavailable(locale: localeID)
      }
      guard recognizer.supportsOnDeviceRecognition else {
        return .modelUnavailable(locale: localeID)
      }
      return .available
    }

    func transcribe(
      preferences: VoiceCapturePreferences,
      onPartial: @escaping @MainActor @Sendable (String) -> Void,
      onTranscribing: @escaping @MainActor @Sendable () -> Void
    ) async throws -> String {
      let localeID = preferences.language.resolvedLocaleIdentifier(
        preferredLanguages: Locale.preferredLanguages)
      guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeID)),
        recognizer.supportsOnDeviceRecognition,
        recognizer.isAvailable
      else {
        throw VoiceCaptureError.onDeviceModelUnavailable(locale: localeID)
      }

      let session = await MainActor.run { () -> ActiveSession in
        stop()
        let created = ActiveSession()
        activeSession = created
        return created
      }
      defer {
        Task { @MainActor in
          session.stop()
          if activeSession === session { activeSession = nil }
        }
      }

      return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          Task { @MainActor in
            Self.startSessionOnMain(
              session: session,
              localeID: localeID,
              continuation: continuation,
              onPartial: onPartial,
              onTranscribing: onTranscribing
            )
          }
        }
      } onCancel: {
        Task { @MainActor in
          session.stop()
        }
      }
    }

    @MainActor
    func finishRecording() {
      activeSession?.finishRecording()
    }

    @MainActor
    func stop() {
      let session = activeSession
      activeSession = nil
      session?.stop()
    }

    // MARK: MainActor setup with nonisolated static audio tap

    @MainActor
    private static func startSessionOnMain(
      session: ActiveSession,
      localeID: String,
      continuation: CheckedContinuation<String, any Error>,
      onPartial: @escaping @MainActor @Sendable (String) -> Void,
      onTranscribing: @escaping @MainActor @Sendable () -> Void
    ) {
      guard !session.isStopped else {
        continuation.resume(throwing: CancellationError())
        return
      }
      session.continuation = continuation

      guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeID)),
        recognizer.supportsOnDeviceRecognition,
        recognizer.isAvailable
      else {
        session.resolve(.failure(VoiceCaptureError.onDeviceModelUnavailable(locale: localeID)))
        return
      }

      let engine = AVAudioEngine()
      let inputNode = engine.inputNode
      let format = inputNode.outputFormat(forBus: 0)
      guard format.sampleRate > 0, format.channelCount > 0 else {
        session.resolve(
          .failure(
            VoiceCaptureError.audioEngineFailed(L10n.string("No active audio input device."))))
        return
      }

      let request = SFSpeechAudioBufferRecognitionRequest()
      // STRICT OFFLINE ENFORCEMENT: audio must never leave this Mac.
      request.requiresOnDeviceRecognition = true
      request.shouldReportPartialResults = true

      inputNode.installTap(
        onBus: 0,
        bufferSize: 1024,
        format: format,
        block: Self.makeAppendTap(request: request)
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
          session.finishRecording()
          return
        }
      }

      let task = recognizer.recognitionTask(with: request) { result, error in
        let transcript = result?.bestTranscription.formattedString
        let isFinal = result?.isFinal ?? false
        let errorCode = (error as NSError?).map { ($0.domain, $0.code) }
        Task { @MainActor in
          if let transcript {
            session.latestTranscript = transcript
            if isFinal {
              onTranscribing()
              session.resolve(.success(transcript))
              return
            } else {
              onPartial(transcript)
            }
          }
          if let (domain, code) = errorCode {
            if session.isStopped {
              session.resolve(.failure(CancellationError()))
            } else if !session.latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
              .isEmpty
            {
              session.resolve(.success(session.latestTranscript))
            } else if domain == "kAFAssistantErrorDomain" && code == 1110 {
              session.resolve(.failure(VoiceCaptureError.emptyTranscript))
            } else {
              session.resolve(
                .failure(
                  VoiceCaptureError.audioEngineFailed(
                    L10n.string("On-device speech recognition failed."))))
            }
          }
        }
      }

      let timeoutTask = Task { @MainActor in
        try? await Task.sleep(for: .seconds(maxCaptureDuration))
        guard !Task.isCancelled else { return }
        onTranscribing()
        session.finishRecording()
        // Ending the audio only asks the recognizer to finalize. The engine and its input tap keep
        // running until `resolve()` returns, which a slow or queued recognizer can delay well past
        // the documented limit, so the microphone is released here too.
        session.stopEngineOnly()
      }

      session.engine = engine
      session.request = request
      session.task = task
      session.observerTask = observerTask
      session.timeoutTask = timeoutTask

      do {
        engine.prepare()
        try engine.start()
      } catch {
        session.resolve(
          .failure(
            VoiceCaptureError.audioEngineFailed(L10n.string("Could not start audio input engine.")))
        )
      }
    }

    /// Built outside `@MainActor` so the real-time audio tap closure carries no actor isolation.
    private nonisolated static func makeAppendTap(
      request: SFSpeechAudioBufferRecognitionRequest
    ) -> AVAudioNodeTapBlock {
      { buffer, _ in
        request.append(buffer)
      }
    }
  }
#endif
