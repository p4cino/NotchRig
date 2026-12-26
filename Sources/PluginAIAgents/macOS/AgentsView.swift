#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  struct AgentsView: View {
    let model: AgentsModel

    @State private var selection: AgentRunRecord.ID?

    var body: some View {
      if let (run, request) = model.nextApproval {
        let key = AgentsModel.ApprovalKey(runID: run.id, requestID: request.id)
        ApprovalView(run: run, request: request) { model.resolve(key, $0) }
          .id(key)
      } else if let run = selectedRun {
        VStack(spacing: 8) {
          if model.runs.count > 1 {
            picker(selecting: run)
          }
          header(of: run)
          LogView(entries: run.log)
        }
      } else {
        ContentUnavailableView(
          "No Agent Runs", systemImage: "sparkles",
          description: Text("Start one with Run in the Jira tab."))
      }
    }

    private var selectedRun: AgentRunRecord? {
      model.runs.first { $0.id == selection } ?? model.runs.first
    }

    private func picker(selecting run: AgentRunRecord) -> some View {
      Picker("Run", selection: Binding(get: { run.id }, set: { selection = $0 })) {
        ForEach(model.runs) { Text($0.title).tag($0.id) }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .controlSize(.small)
    }

    private func header(of run: AgentRunRecord) -> some View {
      HStack {
        Text(run.title).bold()
        Text(statusText(of: run))
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .help(statusText(of: run))
        Spacer()
        if let usage = run.usage {
          Text("\(usage.total) tokens")
            .foregroundStyle(.secondary)
        }
        if run.isRunning {
          Button("Cancel", systemImage: "stop.fill") { model.cancel(run.id) }
        } else {
          Button("Dismiss", systemImage: "xmark") { model.dismiss(run.id) }
        }
      }
      .font(.caption)
      .controlSize(.small)
    }

    private func statusText(of run: AgentRunRecord) -> String {
      switch run.status {
      case .running: "\(run.runnerName): \(run.currentStep)"
      case .succeeded: "\(run.runnerName): Done"
      case .failed(let reason): reason
      case .cancelled: "Cancelled"
      }
    }
  }

  private struct ApprovalView: View {
    let run: AgentRunRecord
    let request: ApprovalRequest
    let decide: (ApprovalDecision) -> Void

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        Label {
          Text(
            verbatim:
              "\(run.runnerName) wants to use \(request.toolName.logExcerpt) for \(run.title)")
        } icon: {
          Image(systemName: "hand.raised")
        }
        .font(.headline)
        // Scrolls instead of truncating: the user must be able to read all of it.
        ScrollView {
          Text(verbatim: request.details)
            .font(.caption.monospaced())
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        HStack {
          Spacer()
          Button("Deny", role: .destructive) { decide(.deny) }
          Button("Approve") { decide(.approve) }
            .buttonStyle(.notchProminent)
        }
      }
    }
  }

  private struct LogView: View {
    let entries: [AgentRunRecord.LogEntry]

    var body: some View {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 3) {
          ForEach(entries) { entry in
            Label {
              Text(verbatim: entry.text)
            } icon: {
              Image(systemName: icon(for: entry.kind))
            }
            .foregroundStyle(entry.kind == .message ? .primary : .secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
          }
        }
        .font(.caption)
        .textSelection(.enabled)
      }
      .defaultScrollAnchor(.bottom)
    }

    private func icon(for kind: AgentRunRecord.LogEntry.Kind) -> String {
      switch kind {
      case .message: "text.bubble"
      case .tool: "wrench.and.screwdriver"
      case .diagnostic: "exclamationmark.circle"
      }
    }
  }
#endif
