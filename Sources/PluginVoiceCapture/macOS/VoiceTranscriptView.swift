#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  /// A finished recording: read and edit it, summarize it, add its tasks, or send it to an agent.
  /// Every action is a button; nothing here runs by itself.
  struct VoiceTranscriptView: View {
    enum Tab: String, CaseIterable, Identifiable {
      case transcript
      case summary
      case agent

      var id: Self { self }

      var title: String {
        switch self {
        case .transcript: L10n.string("Transcript")
        case .summary: L10n.string("Summary")
        case .agent: L10n.string("Agent")
        }
      }
    }

    let model: VoiceCaptureModel
    @Bindable var workspace: VoiceTranscriptWorkspace
    @State private var tab = Tab.transcript

    init(model: VoiceCaptureModel) {
      self.model = model
      self.workspace = model.workspace
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 8) {
          Picker(L10n.string("Section"), selection: $tab) {
            ForEach(Tab.allCases) { Text($0.title).tag($0) }
          }
          .pickerStyle(.segmented)
          .labelsHidden()
          .frame(maxWidth: 260)
          Spacer(minLength: 8)
          // While an agent runs, "Stop" on the Agent tab is the way out: these would cancel it.
          Button(L10n.string("Record Again"), systemImage: "waveform", action: model.beginRecording)
            .controlSize(.small)
            .disabled(workspace.isAgentRunning)
          Button(L10n.string("Discard"), systemImage: "trash", action: workspace.discard)
            .controlSize(.small)
            .disabled(workspace.isAgentRunning)
        }
        switch tab {
        case .transcript: transcriptTab
        case .summary: summaryTab
        case .agent: agentTab
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: Transcript

    private var transcriptTab: some View {
      VStack(alignment: .leading, spacing: 6) {
        TextEditor(text: $workspace.transcript)
          .font(.callout)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .accessibilityLabel(L10n.string("Transcript"))
        HStack(spacing: 8) {
          Button(
            workspace.summaryState == .ready
              ? L10n.string("Summarize Again") : L10n.string("Summarize"),
            systemImage: "text.badge.star"
          ) {
            tab = .summary
            model.summarizeRecording()
          }
          .buttonStyle(.notchProminent)
          .disabled(!workspace.hasText || workspace.isSummarizing)
          Button(L10n.string("Send to Agent…"), systemImage: "sparkles") {
            workspace.agentSource = .transcript
            tab = .agent
          }
          .disabled(!workspace.hasText)
          Spacer(minLength: 8)
        }
        .controlSize(.small)
      }
    }

    // MARK: Summary

    @ViewBuilder private var summaryTab: some View {
      switch workspace.summaryState {
      case .idle:
        VStack(alignment: .leading, spacing: 8) {
          Text(
            L10n.string(
              "Summarize the transcript with the on-device model. Nothing leaves this Mac.")
          )
          .font(.caption)
          .foregroundStyle(.secondary)
          Button(
            L10n.string("Summarize"), systemImage: "text.badge.star",
            action: model.summarizeRecording
          )
          .buttonStyle(.notchProminent)
          .controlSize(.small)
          .disabled(!workspace.hasText)
        }
      case .summarizing:
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text(L10n.string("Summarizing on this Mac…")).font(.caption)
          Spacer()
          Button(L10n.string("Cancel"), systemImage: "xmark", action: workspace.cancelSummary)
            .controlSize(.small)
        }
      case .unavailable(let reason):
        notice(reason.message)
      case .failed(let error):
        notice(error.userMessage)
      case .ready:
        readySummary
      }
    }

    private func notice(_ message: String) -> some View {
      VStack(alignment: .leading, spacing: 8) {
        Label(message, systemImage: "exclamationmark.triangle.fill")
          .font(.caption)
          .foregroundStyle(.orange)
          .lineLimit(3)
        Text(
          L10n.string(
            "A plain summary quotes the first sentences and the lines that look like tasks.")
        )
        .font(.caption2)
        .foregroundStyle(.secondary)
        HStack(spacing: 8) {
          Button(
            L10n.string("Use Plain Summary"), systemImage: "list.bullet",
            action: workspace.useFallbackSummary
          )
          .buttonStyle(.notchProminent)
          Button(L10n.string("No Summary"), action: workspace.dismissSummaryNotice)
        }
        .controlSize(.small)
      }
    }

    private var readySummary: some View {
      VStack(alignment: .leading, spacing: 6) {
        ScrollView(.vertical) {
          VStack(alignment: .leading, spacing: 6) {
            if let summary = workspace.summary {
              Text(
                summary.source == .foundationModels
                  ? L10n.string("On-device model") : L10n.string("Plain summary")
              )
              .font(.caption2)
              .foregroundStyle(.secondary)
              Text(summary.summary)
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if workspace.actionItems.isEmpty {
              Text(L10n.string("No action items found."))
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
              Text(L10n.string("Action items"))
                .font(.caption.weight(.semibold))
              ForEach(workspace.actionItems) { item in
                actionItemRow(item)
              }
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        HStack(spacing: 8) {
          if !workspace.actionItems.isEmpty {
            Button(
              L10n.format("Add All (%lld) to Tasks", workspace.pendingActionItemCount),
              systemImage: "checklist", action: workspace.addAllActionItems
            )
            .buttonStyle(.notchProminent)
            .disabled(workspace.pendingActionItemCount == 0)
          }
          Button(
            L10n.string("Summarize Again"), systemImage: "arrow.clockwise",
            action: model.summarizeRecording
          )
          .disabled(!workspace.hasText)
          if let message = workspace.taskMessage {
            Text(message)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .minimumScaleFactor(0.8)
          }
        }
        .controlSize(.small)
      }
    }

    private func actionItemRow(_ item: VoiceActionItemDraft) -> some View {
      HStack(spacing: 6) {
        TextField(
          L10n.string("Task"),
          text: Binding(
            get: { item.title },
            set: { workspace.setActionItemTitle(item.id, to: $0) })
        )
        .textFieldStyle(.roundedBorder)
        .font(.callout)
        .disabled(item.status == .added)
        .frame(minWidth: 0)
        switch item.status {
        case .added:
          Image(systemName: "checkmark.circle.fill")
            .foregroundStyle(.green)
            .accessibilityLabel(L10n.string("Added"))
        case .failed(let message):
          Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
            .help(message)
            .accessibilityLabel(message)
          addButton(item)
        case .pending:
          addButton(item)
        }
        Button(L10n.string("Remove"), systemImage: "xmark") { workspace.removeActionItem(item.id) }
          .labelStyle(.iconOnly)
          .buttonStyle(.plain)
          .foregroundStyle(.secondary)
      }
    }

    private func addButton(_ item: VoiceActionItemDraft) -> some View {
      Button(L10n.string("Add"), systemImage: "plus") { workspace.addActionItem(item.id) }
        .labelStyle(.iconOnly)
        .controlSize(.small)
        .help(L10n.string("Add this task to Tasks & Planner"))
    }

    // MARK: Agent

    private var agentTab: some View {
      let runners = workspace.runners
      return VStack(alignment: .leading, spacing: 6) {
        if runners.isEmpty {
          Label(
            workspace.isAgentPluginEnabled
              ? L10n.string(
                "No installed AI agent CLI found. Check Settings › Plugins › AI Agents.")
              : L10n.string("No agents are available. Turn on AI Agents in Settings › Plugins."),
            systemImage: "exclamationmark.triangle.fill"
          )
          .font(.caption)
          .foregroundStyle(.orange)
        } else {
          HStack(spacing: 8) {
            Picker(L10n.string("Agent"), selection: $workspace.selectedRunnerID) {
              Text(L10n.string("Choose agent…")).tag(String?.none)
              ForEach(runners) { Text($0.name).tag(Optional($0.id)) }
            }
            .labelsHidden()
            .frame(maxWidth: 200)
            Picker(L10n.string("Send"), selection: $workspace.agentSource) {
              ForEach(VoiceAgentPromptSource.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(maxWidth: 180)
            Spacer(minLength: 0)
          }
          HStack(spacing: 6) {
            TextField(
              L10n.string("Folder"), text: $workspace.agentDirectoryText,
              prompt: Text(L10n.string("Folder the agent works in"))
            )
            .textFieldStyle(.roundedBorder)
            .font(.callout)
            Button(L10n.string("Choose…"), action: workspace.chooseAgentDirectory)
          }
          // The exact text the agent receives, under the header that explains it.
          ScrollView(.vertical) {
            Text(workspace.agentPromptPreview ?? L10n.string("Nothing to send yet."))
              .font(.caption.monospaced())
              .foregroundStyle(.secondary)
              .frame(maxWidth: .infinity, alignment: .leading)
              .textSelection(.enabled)
          }
          .frame(maxHeight: .infinity)
          agentFooter
        }
      }
      .controlSize(.small)
      .onAppear(perform: workspace.refreshRunners)
    }

    @ViewBuilder private var agentFooter: some View {
      HStack(spacing: 8) {
        switch workspace.agentState {
        case .idle:
          Button(
            L10n.string("Send to Agent"), systemImage: "paperplane", action: workspace.sendToAgent
          )
          .buttonStyle(.notchProminent)
          .disabled(workspace.agentPromptPreview == nil)
          Text(
            L10n.string(
              "The text goes to the agent you choose, which may send it to a cloud service. Each agent applies its own permission settings; some run commands without asking."
            )
          )
          .font(.caption2)
          .foregroundStyle(.secondary)
          .lineLimit(2)
        case .running(let name):
          ProgressView().controlSize(.small)
          Text(L10n.format("%@ is running. Check AI Agents for approval requests.", name))
            .font(.caption)
            .lineLimit(1)
          Spacer(minLength: 0)
          Button(L10n.string("Stop"), systemImage: "stop.circle", action: workspace.cancelAgent)
        case .stopping(let name):
          ProgressView().controlSize(.small)
          Text(L10n.format("Stopping %@…", name)).font(.caption)
        case .finished(let name):
          Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
          Text(L10n.format("%@ finished.", name)).font(.caption)
          Spacer(minLength: 0)
          Button(L10n.string("OK"), action: workspace.dismissAgentMessage)
        case .failed(let message):
          Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
          Text(message).font(.caption).lineLimit(2)
          Spacer(minLength: 0)
          Button(L10n.string("OK"), action: workspace.dismissAgentMessage)
        }
      }
    }
  }
#endif
