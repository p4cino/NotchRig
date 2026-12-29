#if os(macOS)
  import Foundation

  /// Wires the providers to the real network and the real disk.
  enum LiveProviders {
    static let factory: AIQuotaModel.ProviderFactory = { provider, configuration, credential in
      switch provider {
      case .claude:
        guard let credential else { return nil }
        return ClaudeCostProvider(
          http: URLSessionQuotaHTTPClient(), credential: credential,
          monthlyBudgetUSD: configuration.claude.monthlyBudgetUSD)
      case .copilot:
        guard let credential else { return nil }
        return CopilotUsageProvider(
          http: URLSessionQuotaHTTPClient(), credential: credential,
          username: configuration.copilot.username, billing: configuration.copilot.billing,
          monthlyAllowance: configuration.copilot.monthlyAllowance)
      case .codex:
        return CodexRolloutProvider(
          source: FileRolloutSource(), directory: configuration.codex.logDirectory)
      case .cursor:
        return CursorUsageProvider(
          sdkSource: SQLiteCursorSDKUsageSource(),
          snapshotSource: configuration.cursor.useEnterpriseSnapshotFallback
            ? SQLiteCursorUsageSnapshotSource() : nil,
          settings: configuration.cursor)
      case .gemini:
        return nil
      }
    }
  }
#endif
