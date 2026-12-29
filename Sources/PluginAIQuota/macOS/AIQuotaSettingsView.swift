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
        Text("Warn at \(model.configuration.warningThreshold)% usage")
      }
      Stepper(
        value: $model.configuration.refreshInterval,
        in: AIQuotaConfiguration.intervalRange,
        step: 60
      ) {
        Text("Refresh every \(model.configuration.refreshInterval / 60) min")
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
      NotSupportedSection()
    }
  }

  private struct SourceNote: View {
    let provider: QuotaProviderID

    var body: some View {
      if case .supported(let source, _, let caveat) = QuotaProviderCatalog.support(for: provider) {
        Text("Source: \(source). \(caveat)")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
  }

  private struct KeyField: View {
    let model: AIQuotaModel
    let provider: QuotaProviderID
    let title: LocalizedStringKey
    let hasKey: Bool
    @State private var key = ""

    var body: some View {
      LabeledContent(title) {
        SecureField(title, text: $key, prompt: Text("Stored in the Keychain"))
          .labelsHidden()
        Button("Save") {
          // A rejected paste stays in the field, so the user can see and fix it.
          if model.saveCredential(key, for: provider) { key = "" }
        }
        .disabled(key.isEmpty)
        Button("Remove", role: .destructive) { model.removeCredential(for: provider) }
          .disabled(!hasKey)
      }
    }
  }

  /// A saved key must stay removable after its provider is turned off.
  private struct RemoveKeyButton: View {
    let model: AIQuotaModel
    let provider: QuotaProviderID

    var body: some View {
      Button("Remove saved \(provider.title) key", role: .destructive) {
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
          model: model, provider: .claude, title: "Admin API key",
          hasKey: model.configuration.claude.hasCredential)
        LabeledContent("Monthly budget (USD)") {
          TextField(
            "Budget", value: $model.configuration.claude.monthlyBudgetUSD,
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
          "GitHub username", text: $model.configuration.copilot.username,
          prompt: Text("octocat"))
        KeyField(
          model: model, provider: .copilot, title: "GitHub token",
          hasKey: model.configuration.copilot.hasCredential)
        Picker("Plan billing", selection: $model.configuration.copilot.billing) {
          ForEach(CopilotSettings.Billing.allCases) { Text($0.title).tag($0) }
        }
        LabeledContent(allowanceTitle) {
          TextField(
            "Allowance", value: $model.configuration.copilot.monthlyAllowance,
            format: .number.precision(.fractionLength(0...2))
          )
          .labelsHidden()
          .multilineTextAlignment(.trailing)
        }
        SourceNote(provider: .copilot)
      }
    }

    private var allowanceTitle: LocalizedStringKey {
      model.configuration.copilot.billing == .aiCredits
        ? "Included credits per month (USD)" : "Included premium requests per month"
    }
  }

  private struct CodexSettingsSection: View {
    @Bindable var model: AIQuotaModel

    var body: some View {
      Toggle("Codex", isOn: $model.configuration.codex.isEnabled)
      if model.configuration.codex.isEnabled {
        LabeledContent("Log folder") {
          TextField(
            "Folder", text: $model.configuration.codex.logDirectory,
            prompt: Text("/Users/you/.codex/sessions")
          )
          .labelsHidden()
          Button("Choose…", action: choose)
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
      panel.message = "Choose the folder where the Codex CLI keeps its sessions."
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
        LabeledContent("Projects folder") {
          TextField(
            "Folder", text: $model.configuration.cursor.projectsDirectory,
            prompt: Text("/Users/you/.cursor/projects")
          )
          .labelsHidden()
          Button("Choose…", action: chooseProjectsFolder)
        }
        LabeledContent("Monthly token budget") {
          TextField(
            "Budget", value: $model.configuration.cursor.monthlyTokenBudget,
            format: .number.precision(.fractionLength(0))
          )
          .labelsHidden()
          .multilineTextAlignment(.trailing)
        }
        Toggle(
          "Use cached enterprise snapshot as fallback",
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
                Button("Auto") {
                  model.configuration.cursor.stateDatabasePath = ""
                }
              }
              Button("Choose…", action: chooseStateDatabase)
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
            Text("Prefer snapshot newer than \(model.configuration.cursor.snapshotMaxAgeHours) h")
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
        return "Auto: "
          + CursorPaths.displayPath(detectedStateDatabasePath, homeDirectory: homeDirectory)
      }
      return "Not found automatically"
    }

    private func chooseProjectsFolder() {
      let panel = NSOpenPanel()
      panel.canChooseFiles = false
      panel.canChooseDirectories = true
      panel.allowsMultipleSelection = false
      panel.showsHiddenFiles = true
      panel.message = "Choose the folder where Cursor / Grok Build keeps its project stores."
      guard panel.runModal() == .OK, let url = panel.url else { return }
      model.configuration.cursor.projectsDirectory = url.path(percentEncoded: false)
    }

    private func chooseStateDatabase() {
      let panel = NSOpenPanel()
      panel.canChooseFiles = true
      panel.canChooseDirectories = false
      panel.allowsMultipleSelection = false
      panel.showsHiddenFiles = true
      panel.message = "Choose the Cursor / Grok Build state.vscdb file (read-only)."
      guard panel.runModal() == .OK, let url = panel.url else { return }
      model.configuration.cursor.stateDatabasePath = url.path(percentEncoded: false)
    }
  }

  private struct NotSupportedSection: View {
    var body: some View {
      ForEach(QuotaProviderCatalog.unsupported) { provider in
        if case .unsupported(let reason) = QuotaProviderCatalog.support(for: provider) {
          VStack(alignment: .leading, spacing: 2) {
            Text("\(provider.title) — not supported")
            Text(reason)
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
      }
    }
  }
#endif
