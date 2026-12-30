#if os(macOS)
  import AppKit
  import SwiftUI

  struct AIQuotaSettingsView: View {
    @Bindable var model: AIQuotaModel

    var body: some View {
      Stepper(
        value: $model.configuration.warningThreshold,
        in: AIQuotaConfiguration.thresholdRange
      ) {
        Text(L10n.format("Warn at %lld%% usage", model.configuration.warningThreshold))
      }
      Stepper(
        value: $model.configuration.refreshInterval,
        in: AIQuotaConfiguration.intervalRange,
        step: 60
      ) {
        Text(L10n.format("Refresh every %lld min", model.configuration.refreshInterval / 60))
      }
      if let notice = model.notice {
        Text(notice)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      ClaudeSettingsSection(model: model)
      CopilotSettingsSection(model: model)
      CodexSettingsSection(model: model)
      CursorSettingsSection(model: model)
      UsageSettingsSection(model: model)
      NotSupportedSection()
    }
  }

  private struct SourceNote: View {
    let provider: QuotaProviderID

    var body: some View {
      if case .supported(let source, let caveat) = QuotaProviderCatalog.support(for: provider) {
        Text(L10n.format("Source: %1$@. %2$@", source, caveat))
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
  }

  private struct KeyField: View {
    let model: AIQuotaModel
    let provider: QuotaProviderID
    let title: String
    let hasKey: Bool
    @State private var key = ""

    var body: some View {
      LabeledContent(title) {
        SecureField(title, text: $key, prompt: Text(L10n.string("Stored in the Keychain")))
          .labelsHidden()
        Button(L10n.string("Save")) {
          // A rejected paste stays in the field, so the user can see and fix it.
          if model.saveCredential(key, for: provider) { key = "" }
        }
        .disabled(key.isEmpty)
        Button(L10n.string("Remove"), role: .destructive) { model.removeCredential(for: provider) }
          .disabled(!hasKey)
      }
    }
  }

  /// A saved key must stay removable after its provider is turned off.
  private struct RemoveKeyButton: View {
    let model: AIQuotaModel
    let provider: QuotaProviderID

    var body: some View {
      Button(L10n.format("Remove saved %@ key", provider.title), role: .destructive) {
        model.removeCredential(for: provider)
      }
    }
  }

  private struct ClaudeSettingsSection: View {
    @Bindable var model: AIQuotaModel

    var body: some View {
      Toggle("Claude", isOn: $model.configuration.claude.isEnabled)
      if !model.configuration.claude.isEnabled, model.configuration.claude.hasCredential {
        RemoveKeyButton(model: model, provider: .claude)
      }
      if model.configuration.claude.isEnabled {
        KeyField(
          model: model, provider: .claude, title: L10n.string("Admin API key"),
          hasKey: model.configuration.claude.hasCredential)
        LabeledContent(L10n.string("Monthly budget (USD)")) {
          TextField(
            L10n.string("Budget"), value: $model.configuration.claude.monthlyBudgetUSD,
            format: .number.precision(.fractionLength(0...2))
          )
          .labelsHidden()
          .multilineTextAlignment(.trailing)
        }
        SourceNote(provider: .claude)
      }
    }
  }

  private struct CopilotSettingsSection: View {
    @Bindable var model: AIQuotaModel

    var body: some View {
      Toggle("GitHub Copilot", isOn: $model.configuration.copilot.isEnabled)
      if !model.configuration.copilot.isEnabled, model.configuration.copilot.hasCredential {
        RemoveKeyButton(model: model, provider: .copilot)
      }
      if model.configuration.copilot.isEnabled {
        TextField(
          L10n.string("GitHub username"), text: $model.configuration.copilot.username,
          prompt: Text("octocat"))
        KeyField(
          model: model, provider: .copilot, title: L10n.string("GitHub token"),
          hasKey: model.configuration.copilot.hasCredential)
        Picker(L10n.string("Plan billing"), selection: $model.configuration.copilot.billing) {
          ForEach(CopilotSettings.Billing.allCases) { Text($0.title).tag($0) }
        }
        LabeledContent(allowanceTitle) {
          TextField(
            L10n.string("Allowance"), value: $model.configuration.copilot.monthlyAllowance,
            format: .number.precision(.fractionLength(0...2))
          )
          .labelsHidden()
          .multilineTextAlignment(.trailing)
        }
        SourceNote(provider: .copilot)
      }
    }

    private var allowanceTitle: String {
      model.configuration.copilot.billing == .aiCredits
        ? L10n.string("Included credits per month (USD)")
        : L10n.string("Included premium requests per month")
    }
  }

  private struct CodexSettingsSection: View {
    @Bindable var model: AIQuotaModel

    var body: some View {
      Toggle("Codex", isOn: $model.configuration.codex.isEnabled)
      if model.configuration.codex.isEnabled {
        LabeledContent(L10n.string("Log folder")) {
          TextField(
            L10n.string("Folder"), text: $model.configuration.codex.logDirectory,
            prompt: Text("/Users/you/.codex/sessions")
          )
          .labelsHidden()
          Button(L10n.string("Choose…"), action: choose)
        }
        SourceNote(provider: .codex)
      }
    }

    private func choose() {
      let panel = NSOpenPanel()
      panel.canChooseFiles = false
      panel.canChooseDirectories = true
      panel.allowsMultipleSelection = false
      panel.showsHiddenFiles = true
      panel.message = L10n.string("Choose the folder where the Codex CLI keeps its sessions.")
      guard panel.runModal() == .OK, let url = panel.url else { return }
      model.configuration.codex.logDirectory = url.path(percentEncoded: false)
    }
  }

  private struct CursorSettingsSection: View {
    @Bindable var model: AIQuotaModel
    @State private var detectedStateDatabasePath: String?

    var body: some View {
      Toggle("Cursor / Grok Build", isOn: $model.configuration.cursor.isEnabled)
      if model.configuration.cursor.isEnabled {
        LabeledContent(L10n.string("Projects folder")) {
          TextField(
            L10n.string("Folder"), text: $model.configuration.cursor.projectsDirectory,
            prompt: Text("/Users/you/.cursor/projects")
          )
          .labelsHidden()
          Button(L10n.string("Choose…"), action: chooseProjectsFolder)
        }
        LabeledContent(L10n.string("Monthly token budget")) {
          TextField(
            L10n.string("Budget"), value: $model.configuration.cursor.monthlyTokenBudget,
            format: .number.precision(.fractionLength(0))
          )
          .labelsHidden()
          .multilineTextAlignment(.trailing)
        }
        Toggle(
          L10n.string("Use cached enterprise snapshot as fallback"),
          isOn: $model.configuration.cursor.useEnterpriseSnapshotFallback)
        if model.configuration.cursor.useEnterpriseSnapshotFallback {
          LabeledContent("state.vscdb") {
            HStack(spacing: 6) {
              Text(stateDatabaseDisplayText)
                .font(.caption)
                .foregroundStyle(isStateDatabaseMissing ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .trailing)
              if !model.configuration.cursor.stateDatabasePath.isEmpty {
                Button(L10n.string("Auto")) {
                  model.configuration.cursor.stateDatabasePath = ""
                }
              }
              Button(L10n.string("Choose…"), action: chooseStateDatabase)
            }
          }
          .task(id: model.configuration.cursor.stateDatabasePath) {
            if model.configuration.cursor.stateDatabasePath.isEmpty {
              detectedStateDatabasePath = SQLiteCursorUsageSnapshotSource.detectStateDatabase()
            }
          }
          Stepper(
            value: $model.configuration.cursor.snapshotMaxAgeHours,
            in: CursorSettings.snapshotMaxAgeRange
          ) {
            Text(
              L10n.format(
                "Prefer snapshot newer than %lld h",
                model.configuration.cursor.snapshotMaxAgeHours))
          }
        }
        SourceNote(provider: .cursor)
      }
    }

    private var homeDirectory: String {
      FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
    }

    private var isStateDatabaseMissing: Bool {
      model.configuration.cursor.stateDatabasePath.isEmpty && detectedStateDatabasePath == nil
    }

    private var stateDatabaseDisplayText: String {
      let override = model.configuration.cursor.stateDatabasePath
      if !override.isEmpty {
        return CursorPaths.displayPath(override, homeDirectory: homeDirectory)
      }
      if let detectedStateDatabasePath {
        return L10n.format(
          "Auto: %@",
          CursorPaths.displayPath(detectedStateDatabasePath, homeDirectory: homeDirectory)
        )
      }
      return L10n.string("Not found automatically")
    }

    private func chooseProjectsFolder() {
      let panel = NSOpenPanel()
      panel.canChooseFiles = false
      panel.canChooseDirectories = true
      panel.allowsMultipleSelection = false
      panel.showsHiddenFiles = true
      panel.message = L10n.string(
        "Choose the folder where Cursor / Grok Build keeps its project stores.")
      guard panel.runModal() == .OK, let url = panel.url else { return }
      model.configuration.cursor.projectsDirectory = url.path(percentEncoded: false)
    }

    private func chooseStateDatabase() {
      let panel = NSOpenPanel()
      panel.canChooseFiles = true
      panel.canChooseDirectories = false
      panel.allowsMultipleSelection = false
      panel.showsHiddenFiles = true
      panel.message = L10n.string("Choose the Cursor / Grok Build state.vscdb file (read-only).")
      guard panel.runModal() == .OK, let url = panel.url else { return }
      model.configuration.cursor.stateDatabasePath = url.path(percentEncoded: false)
    }
  }

  private struct UsageSettingsSection: View {
    @Bindable var model: AIQuotaModel

    var body: some View {
      Toggle(L10n.string("Track local AI usage"), isOn: $model.configuration.usage.tracksLocalUsage)
      Text(
        L10n.string(
          "Reads the logs that AI tools keep on this Mac (Antigravity: ~/.gemini/antigravity) to show tokens and cost per day and model. Only counts, model names and times are kept, and nothing leaves your Mac."
        )
      )
      .font(.caption)
      .foregroundStyle(.secondary)
      if model.configuration.usage.tracksLocalUsage {
        Stepper(
          value: $model.configuration.usage.retentionDays,
          in: AIUsageSettings.retentionRange
        ) {
          Text(L10n.format("Keep %lld days of history", model.configuration.usage.retentionDays))
        }
        Toggle(
          L10n.string("Refresh prices online"),
          isOn: $model.configuration.usage.refreshesPricesOnline)
        Text(
          L10n.string(
            "Off: prices come from a table that ships with the app. On: Refresh also downloads the public LiteLLM price list from raw.githubusercontent.com. Nothing about you is sent."
          )
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        if model.configuration.usage.refreshesPricesOnline {
          HStack {
            Button(L10n.string("Refresh prices now"), action: model.usage.refreshPricesNow)
              .disabled(model.usage.isScanning)
            if let notice = model.usage.priceNotice {
              Text(notice)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
          }
        }
        TextField(
          L10n.string("Model aliases"), text: $model.configuration.usage.modelAliasText,
          prompt: Text("antigravity-m556 = gemini-2.5-pro"), axis: .vertical
        )
        .lineLimit(1...4)
        Text(
          L10n.string(
            "One per line. Antigravity does not name its models, so a model is unpriced until you map it to a priced one."
          )
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
    }
  }

  private struct NotSupportedSection: View {
    var body: some View {
      ForEach(QuotaProviderCatalog.unsupported) { provider in
        if case .unsupported(let reason) = QuotaProviderCatalog.support(for: provider) {
          VStack(alignment: .leading, spacing: 2) {
            Text(L10n.format("%@ — not supported", provider.title))
            Text(reason)
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
      }
    }
  }
#endif
