#if os(macOS)
  import Foundation
  import Synchronization

  /// Routes transcription strictly to the user-selected offline engine with NO silent cross-engine
  /// fallback (so a misconfigured `whisper.cpp` never unexpectedly prompts for Speech Recognition).
  final class CompositeVoiceTranscriber: VoiceTranscriber, Sendable {
    private let appleSpeech = AppleSpeechTranscriber()
    private let whisperCpp = WhisperCppTranscriber()
    private let activeEngine = Mutex<VoiceEngineKind?>(nil)

    func availability(for preferences: VoiceCapturePreferences) -> VoiceTranscriberAvailability {
      switch preferences.engine {
      case .appleSpeech: appleSpeech.availability(for: preferences)
      case .whisperCpp: whisperCpp.availability(for: preferences)
      }
    }

    func transcribe(
      preferences: VoiceCapturePreferences,
      onPartial: @escaping @MainActor @Sendable (String) -> Void,
      onTranscribing: @escaping @MainActor @Sendable () -> Void
    ) async throws -> String {
      activeEngine.withLock { $0 = preferences.engine }
      defer {
        activeEngine.withLock { $0 = nil }
      }
      switch preferences.engine {
      case .appleSpeech:
        return try await appleSpeech.transcribe(
          preferences: preferences, onPartial: onPartial, onTranscribing: onTranscribing)
      case .whisperCpp:
        return try await whisperCpp.transcribe(
          preferences: preferences, onPartial: onPartial, onTranscribing: onTranscribing)
      }
    }

    @MainActor
    func finishRecording() {
      switch activeEngine.withLock({ $0 }) {
      case .appleSpeech: appleSpeech.finishRecording()
      case .whisperCpp: whisperCpp.finishRecording()
      case nil: break
      }
    }

    @MainActor
    func stop() {
      activeEngine.withLock { $0 = nil }
      appleSpeech.stop()
      whisperCpp.stop()
    }
  }
#endif
