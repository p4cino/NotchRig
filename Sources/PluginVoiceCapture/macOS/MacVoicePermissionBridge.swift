#if os(macOS)
  import AVFoundation
  import EventKit
  import Foundation
  import Speech

  /// Lazily invokes macOS privacy prompts only when invoked inside `context.requestAccess`.
  struct MacVoicePermissionBridge: VoicePermissionBridge, Sendable {
    func requestMicrophone() async -> Bool {
      await AVCaptureDevice.requestAccess(for: .audio)
    }

    func requestSpeechRecognition() async -> Bool {
      await withCheckedContinuation { continuation in
        SFSpeechRecognizer.requestAuthorization { status in
          continuation.resume(returning: status == .authorized)
        }
      }
    }

    func requestReminders() async -> Bool {
      let store = EKEventStore()
      do {
        return try await withCheckedThrowingContinuation { continuation in
          store.requestFullAccessToReminders { @Sendable granted, error in
            if let error {
              continuation.resume(throwing: error)
            } else {
              continuation.resume(returning: granted)
            }
          }
        }
      } catch {
        return false
      }
    }

    func requestCalendars() async -> Bool {
      let store = EKEventStore()
      do {
        return try await withCheckedThrowingContinuation { continuation in
          store.requestFullAccessToEvents { @Sendable granted, error in
            if let error {
              continuation.resume(throwing: error)
            } else {
              continuation.resume(returning: granted)
            }
          }
        }
      } catch {
        return false
      }
    }
  }
#endif
