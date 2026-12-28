#if os(macOS)
  import Foundation

  #if canImport(FoundationModels)
    import FoundationModels

    /// What the on-device model fills in. Guided generation, so the answer is a typed value and
    /// not text to parse.
    @Generable
    struct VoiceSummaryGeneration {
      @Guide(description: "At most three short sentences with the main points of the transcript.")
      var summary: String

      @Guide(
        description:
          "Tasks that someone clearly has to do, as short imperative phrases. Empty when there are none.",
        .maximumCount(VoiceSummaryLimits.maxActionItems)
      )
      var actionItems: [String]
    }
  #endif

  /// Summarizes with Apple's on-device Foundation Models and nothing else. There is no network
  /// path in this type: when the model is unavailable it says so and stops.
  ///
  /// The transcript is untrusted text, so it is wrapped in delimiters (see `VoiceSummaryPrompt`),
  /// and the answer is validated by the caller before anyone sees it.
  struct FoundationModelsVoiceSummarizer: VoiceSummarizer, Sendable {
    func availability() -> VoiceSummarizerAvailability {
      #if canImport(FoundationModels)
        switch SystemLanguageModel.default.availability {
        case .available:
          return .available
        case .unavailable(let reason):
          switch reason {
          case .deviceNotEligible: return .unavailable(.deviceNotEligible)
          case .appleIntelligenceNotEnabled: return .unavailable(.appleIntelligenceDisabled)
          case .modelNotReady: return .unavailable(.modelNotReady)
          @unknown default: return .unavailable(.unknown)
          }
        }
      #else
        return .unavailable(.frameworkMissing)
      #endif
    }

    func summarize(
      _ transcript: String, language: VoiceLanguage
    ) async throws -> VoiceSummaryResult {
      #if canImport(FoundationModels)
        if case .unavailable(let reason) = availability() {
          throw VoiceSummaryError.unavailable(reason)
        }
        let text = VoiceTranscriptText.normalized(transcript)
        guard !text.isEmpty else { throw VoiceSummaryError.emptyTranscript }

        let session = LanguageModelSession(instructions: VoiceSummaryPrompt.instructions)
        let response: LanguageModelSession.Response<VoiceSummaryGeneration>
        do {
          response = try await session.respond(
            to: VoiceSummaryPrompt.prompt(transcript: text, language: language),
            generating: VoiceSummaryGeneration.self)
        } catch let error as LanguageModelSession.GenerationError {
          throw Self.map(error)
        }
        return try VoiceSummaryValidator.validated(
          summary: response.content.summary,
          actionItems: response.content.actionItems,
          source: .foundationModels)
      #else
        throw VoiceSummaryError.unavailable(.frameworkMissing)
      #endif
    }

    #if canImport(FoundationModels)
      private static func map(_ error: LanguageModelSession.GenerationError) -> VoiceSummaryError {
        switch error {
        case .exceededContextWindowSize: .contextTooLong
        case .guardrailViolation, .refusal: .refused
        case .unsupportedLanguageOrLocale: .unsupportedLanguage
        case .assetsUnavailable: .unavailable(.modelNotReady)
        default: .failed
        }
      }
    #endif
  }
#endif
