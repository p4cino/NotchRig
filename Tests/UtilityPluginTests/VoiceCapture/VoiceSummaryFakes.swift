import Foundation
import NotchPluginSDK
import Synchronization

@testable import PluginVoiceCapture

/// A summarizer whose answer, availability and timing the test controls.
final class VoiceSummaryFakeSummarizer: VoiceSummarizer, Sendable {
  struct State {
    var availability: VoiceSummarizerAvailability = .available
    var result: Result<VoiceSummaryResult, any Error> = .success(
      VoiceSummaryResult(
        summary: "A short summary.", actionItems: ["Call Anna", "Send the report"],
        source: .foundationModels))
    var hold = false
    var calls = 0
    var availabilityChecks = 0
    var lastTranscript: String?
    var lastLanguage: VoiceLanguage?
    var pending: CheckedContinuation<Void, Never>?
  }

  let state = Mutex(State())

  func availability() -> VoiceSummarizerAvailability {
    state.withLock { s in
      s.availabilityChecks += 1
      return s.availability
    }
  }

  func summarize(_ transcript: String, language: VoiceLanguage) async throws -> VoiceSummaryResult {
    let hold = state.withLock { s -> Bool in
      s.calls += 1
      s.lastTranscript = transcript
      s.lastLanguage = language
      return s.hold
    }
    if hold {
      await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
          state.withLock { $0.pending = continuation }
        }
      } onCancel: {
        release()
      }
      try Task.checkCancellation()
    }
    return try state.withLock { $0.result }.get()
  }

  /// Lets a held `summarize` call return.
  func release() {
    let continuation = state.withLock { s -> CheckedContinuation<Void, Never>? in
      let pending = s.pending
      s.pending = nil
      return pending
    }
    continuation?.resume()
  }
}

/// Stands in for the AI Agents plugin.
@MainActor
final class VoiceAgentFakeHandoff: VoiceAgentHandoff {
  var runners: [VoiceAgentRunner] = [
    VoiceAgentRunner(id: "claude", name: "Claude Code"),
    VoiceAgentRunner(id: "custom-1", name: "My Agent"),
  ]
  var failure: VoiceAgentHandoffError?
  var holds = false
  private(set) var requests: [VoiceAgentRequest] = []
  private(set) var cancelledRuns = 0
  private var pending: CheckedContinuation<Void, Never>?

  func run(_ request: VoiceAgentRequest) async throws(VoiceAgentHandoffError) {
    requests.append(request)
    if let failure { throw failure }
    guard holds else { return }
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        pending = continuation
      }
    } onCancel: {
      Task { @MainActor in self.release() }
    }
    if Task.isCancelled {
      cancelledRuns += 1
      throw .cancelled
    }
  }

  func release() {
    let continuation = pending
    pending = nil
    continuation?.resume()
  }
}

@MainActor
final class VoiceAgentFakeFolderChooser: VoiceFolderChooser {
  var result: URL?
  var holds = false
  private(set) var calls = 0
  private var pending: CheckedContinuation<Void, Never>?

  func chooseFolder() async -> URL? {
    calls += 1
    if holds {
      await withCheckedContinuation { continuation in
        pending = continuation
      }
    }
    return result
  }

  var isPanelOpen: Bool { pending != nil }

  /// Closes the panel the user had open.
  func closePanel() {
    let continuation = pending
    pending = nil
    continuation?.resume()
  }
}
