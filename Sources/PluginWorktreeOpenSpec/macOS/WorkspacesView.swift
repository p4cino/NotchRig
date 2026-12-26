#if os(macOS)
  import AppKit
  import DevHubCore
  import NotchPluginSDK
  import SwiftUI

  struct WorkspacesView: View {
    let model: WorkspaceModel

    @State private var reviewedKey: IssueKey?

    var body: some View {
      Group {
        if let record = reviewedRecord, let proposal = record.proposal {
          ReviewView(model: model, record: record, proposal: proposal) { reviewedKey = nil }
        } else if model.records.isEmpty {
          ContentUnavailableView(
            "No Worktrees", systemImage: "arrow.triangle.branch",
            description: Text(model.notice ?? emptyHint))
        } else {
          list
        }
      }
      .onAppear(perform: model.refresh)
      // On disappearing, because ending the top activity can switch the notch to another tab.
      .onDisappear(perform: model.acknowledgeResults)
    }

    private var emptyHint: String {
      model.configuration.mappings.isEmpty
        ? "Connect a Jira project to a repository in Settings › Plugins."
        : "Start one with Run in the Jira tab."
    }

    private var reviewedRecord: WorkspaceRecord? {
      model.records.first { $0.key == reviewedKey }
    }

    private var list: some View {
      ScrollView {
        LazyVStack(spacing: 6) {
          if let notice = model.notice {
            Text(notice).font(.caption).foregroundStyle(.secondary)
          }
          ForEach(model.records) { record in
            WorkspaceRow(model: model, record: record) { reviewedKey = record.key }
          }
        }
      }
    }
  }

  private struct WorkspaceRow: View {
    let model: WorkspaceModel
    let record: WorkspaceRecord
    let review: () -> Void

    var body: some View {
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 8) {
          Text(record.key.description).font(.caption.monospaced())
          Text(record.statusText).foregroundStyle(.secondary).lineLimit(1)
          Spacer(minLength: 0)
          actions
        }
        if case .failed(let reason) = record.phase {
          Text(verbatim: reason)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .help(reason)
        }
        if let count = record.changesBlockingRemoval {
          HStack {
            Text("\(count) uncommitted files would be lost. The branch is kept.").font(.caption)
            Spacer(minLength: 0)
            Button("Keep") { model.keepWorktree(record.key) }
            Button("Remove Anyway", role: .destructive) {
              model.remove(record.key, discardingChanges: true)
            }
          }
        }
      }
      .controlSize(.small)
    }

    @ViewBuilder private var actions: some View {
      if record.isBusy {
        Button("Cancel", systemImage: "stop.fill") { model.cancel(record.key) }
      } else {
        if record.proposal != nil {
          Button("Review", systemImage: "doc.text", action: review)
        }
        if let worktree = record.worktree {
          Button("Show in Finder", systemImage: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting([worktree.directory])
          }
          .labelStyle(.iconOnly)
          Button("Remove Worktree", systemImage: "trash") { model.remove(record.key) }
            .labelStyle(.iconOnly)
        } else {
          Button("Dismiss", systemImage: "xmark") { model.dismiss(record.key) }
            .labelStyle(.iconOnly)
        }
      }
    }
  }

  /// The proposal, design and tasks, with a button that implements them.
  private struct ReviewView: View {
    let model: WorkspaceModel
    let record: WorkspaceRecord
    let proposal: ChangeProposal
    let close: () -> Void

    var body: some View {
      VStack(spacing: 8) {
        HStack {
          Button("Back", systemImage: "chevron.left", action: close)
            .labelStyle(.iconOnly)
          Text(proposal.name).bold().lineLimit(1)
          Spacer()
          if record.canApply {
            Button("Apply", systemImage: "hammer") {
              model.apply(record.key)
              close()
            }
            .buttonStyle(.notchProminent)
            .disabled(model.applyRunner == nil)
            .help(model.applyRunner.map { "Implement with \($0.name)" } ?? "AI Agents is off")
          }
        }
        .controlSize(.small)
        ScrollView {
          Text(verbatim: proposal.document)
            .font(.caption)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
  }
#endif
