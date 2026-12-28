#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  /// A finished recording: read and edit it, summarize it, add its tasks, or send it to an agent.
  /// Every action is a button; nothing here runs by itself.
  struct VoiceTranscriptView: View {
    enum Tab: String, CaseIterable, Identifiable {
      case transcript = "Transcript"
      case summary = "Summary"
      case agent = "Agent"

      var id: Self { self }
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
          Picker("Section", selection: $tab) {
            ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
          }
          .pickerStyle(.segmented)
          .labelsHidden()
          .frame(maxWidth: 260)
          Spacer(minLength: 8)
          // While an agent runs, "Stop" on the Agent tab is the way out: these would cancel it.
          Button("Record Again", systemImage: "waveform", action: model.beginRecording)
            .controlSize(.small)
            .disabled(workspace.isAgentRunning)
          Button("Discard", systemImage: "trash", action: workspace.discard)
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
          .accessibilityLabel("Transcript")
        HStack(spacing: 8) {
          Button(
            workspace.summaryState == .ready ? "Summarize Again" : "Summarize",
            systemImage: "text.badge.star"
          ) {
            tab = .summary
            model.summarizeRecording()
          }
          .buttonStyle(.notchProminent)
          .disabled(!workspace.hasText || workspace.isSummarizing)
          Button("Send to Agent…", systemImage: "sparkles") {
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
          Text("Summarize the transcript with the on-device model. Nothing leaves this Mac.")
            .font(.caption)
            .foregroundStyle(.secondary)
          Button("Summarize", systemImage: "text.badge.star", action: model.summarizeRecording)
            .buttonStyle(.notchProminent)
            .controlSize(.small)
            .disabled(!workspace.hasText)
        }
      case .summarizing:
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text("Summarizing on this Mac…").font(.caption)
          Spacer()
          Button("Cancel", systemImage: "xmark", action: workspace.cancelSummary)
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
        Text("A plain summary quotes the first sentences and the lines that look like tasks.")
          .font(.caption2)
          .foregroundStyle(.secondary)
        HStack(spacing: 8) {
          Button(
            "Use Plain Summary", systemImage: "list.bullet", action: workspace.useFallbackSummary
          )
          .buttonStyle(.notchProminent)
          Button("No Summary", action: workspace.dismissSummaryNotice)
        }
        .controlSize(.small)
      }
    }

    private var readySummary: some View {
      VStack(alignment: .leading, spacing: 6) {
        ScrollView(.vertical) {
          VStack(alignment: .leading, spacing: 6) {
            if let summary = workspace.summary {
              Text(summary.source == .foundationModels ? "On-device model" : "Plain summary")
                .font(.caption2)
                .foregroundStyle(.secondary)
              Text(summary.summary)
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if workspace.actionItems.isEmpty {
              Text("No action items found.")
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
              Text("Action items")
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
              "Add All (\(workspace.pendingActionItemCount)) to Tasks",
              systemImage: "checklist", action: workspace.addAllActionItems
            )
            .buttonStyle(.notchProminent)
            .disabled(workspace.pendingActionItemCount == 0)
          }
          Button(
            "Summarize Again", systemImage: "arrow.clockwise", action: model.summarizeRecording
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
          "Task",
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
            .accessibilityLabel("Added")
        case .failed(let message):
          Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
            .help(message)
            .accessibilityLabel(message)
          addButton(item)
        case .pending:
          addButton(item)
        }
        Button("Remove", systemImage: "xmark") { workspace.removeActionItem(item.id) }
          .labelStyle(.iconOnly)
          .buttonStyle(.plain)
          .foregroundStyle(.secondary)
      }
    }

    private func addButton(_ item: VoiceActionItemDraft) -> some View {
      Button("Add", systemImage: "plus") { workspace.addActionItem(item.id) }
        .labelStyle(.iconOnly)
        .controlSize(.small)
        .help("Add this task to Tasks & Planner")
    }

    // MARK: Agent

    private var agentTab: some View {
      let runners = workspace.runners
      return VStack(alignment: .leading, spacing: 6) {
        if runners.isEmpty {
          Label(
            "No agents are available. Turn on AI Agents in Settings › Plugins.",
            systemImage: "exclamationmark.triangle.fill"
          )
          .font(.caption)
          .foregroundStyle(.orange)
        } else {
          HStack(spacing: 8) {
            Picker("Agent", selection: $workspace.selectedRunnerID) {
              Text("Choose agent…").tag(String?.none)
              ForEach(runners) { Text($0.name).tag(Optional($0.id)) }
            }
            .labelsHidden()
            .frame(maxWidth: 200)
            Picker("Send", selection: $workspace.agentSource) {
              ForEach(VoiceAgentPromptSource.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(maxWidth: 180)
            Spacer(minLength: 0)
          }
          HStack(spacing: 6) {
            TextField(
              "Folder", text: $workspace.agentDirectoryText,
              prompt: Text("Folder the agent works in")
            )
            .textFieldStyle(.roundedBorder)
            .font(.callout)
            Button("Choose…", action: workspace.chooseAgentDirectory)
          }
          // The exact text the agent receives, under the header that explains it.
          ScrollView(.vertical) {
            Text(workspace.agentPromptPreview ?? "Nothing to send yet.")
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
    }

    @ViewBuilder private var agentFooter: some View {
      HStack(spacing: 8) {
        switch workspace.agentState {
        case .idle:
          Button("Send to Agent", systemImage: "paperplane", action: workspace.sendToAgent)
            .buttonStyle(.notchProminent)
            .disabled(workspace.agentPromptPreview == nil)
          Text(
            "The text goes to the agent you choose, which may send it to a cloud service. "
              + "Each agent applies its own permission settings; some run commands without asking."
          )
          .font(.caption2)
          .foregroundStyle(.secondary)
          .lineLimit(2)
        case .running(let name):
          ProgressView().controlSize(.small)
          Text("\(name) is running. Check AI Agents for approval requests.")
            .font(.caption)
            .lineLimit(1)
          Spacer(minLength: 0)
          Button("Stop", systemImage: "stop.circle", action: workspace.cancelAgent)
        case .stopping(let name):
          ProgressView().controlSize(.small)
          Text("Stopping \(name)…").font(.caption)
        case .finished(let name):
          Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
          Text("\(name) finished.").font(.caption)
          Spacer(minLength: 0)
          Button("OK", action: workspace.dismissAgentMessage)
        case .failed(let message):
          Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
          Text(message).font(.caption).lineLimit(2)
          Spacer(minLength: 0)
          Button("OK", action: workspace.dismissAgentMessage)
        }
      }
    }
  }
#endif
