#if os(macOS)
  import SwiftUI

  struct PRMonitorView: View {
    let model: PRMonitorModel

    var body: some View {
      VStack(spacing: 8) {
        header
        banner
        content
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      // Leaving the tab counts as having looked: marking on appearance would clear the dots and the
      // notch's activity the moment hovering expands it.
      .onDisappear(perform: model.markReviewsSeen)
    }

    private var header: some View {
      HStack(spacing: 8) {
        Text(isGitLab ? L10n.string("Merge Requests") : L10n.string("Pull Requests"))
          .font(.subheadline.weight(.semibold))
          .lineLimit(1)
        if let summary {
          Text(summary)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
        }
        Spacer(minLength: 0)
        if model.state == .loading {
          ProgressView().controlSize(.small)
        }
        Button(L10n.string("Refresh"), systemImage: "arrow.clockwise", action: model.refresh)
          .labelStyle(.iconOnly)
          .disabled(model.state == .loading)
      }
      .controlSize(.small)
    }

    /// The failure takes precedence over a notice, because the list below may be stale.
    @ViewBuilder private var banner: some View {
      if case .failed(let reason) = model.state {
        Label(reason, systemImage: "exclamationmark.triangle")
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.tail)
      } else if let notice = model.notice {
        Text(notice)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.tail)
      }
    }

    @ViewBuilder private var content: some View {
      if !model.configuration.isConnected {
        message(
          L10n.format("Add a %@ token in Settings › Plugins.", model.configuration.provider.title),
          systemImage: "gearshape")
      } else if let snapshot = model.snapshot {
        if snapshot.authored.isEmpty && snapshot.reviewRequests.isEmpty {
          message(
            isGitLab
              ? L10n.string("No open merge requests.") : L10n.string("No open pull requests."),
            systemImage: "checkmark.circle")
        } else {
          ScrollView {
            VStack(alignment: .leading, spacing: 12) {
              section(
                isGitLab
                  ? L10n.string("Your merge requests") : L10n.string("Your pull requests"),
                snapshot.authored, isReviewList: false)
              section(
                L10n.string("Review requested"), snapshot.reviewRequests, isReviewList: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
          }
        }
      } else if model.state == .loading {
        ProgressView().controlSize(.small)
      }
    }

    private var isGitLab: Bool {
      model.configuration.provider == .gitlab
    }

    private func section(
      _ title: String, _ pullRequests: [PullRequest], isReviewList: Bool
    ) -> some View {
      VStack(alignment: .leading, spacing: 4) {
        if !pullRequests.isEmpty {
          Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .lineLimit(1)
          ForEach(pullRequests) { pullRequest in
            PullRequestRow(
              model: model,
              pullRequest: pullRequest,
              isUnread: isReviewList && model.unreadReviewIDs.contains(pullRequest.id))
          }
        }
      }
    }

    private func message(_ text: String, systemImage: String) -> some View {
      Label(text, systemImage: systemImage)
        .font(.callout)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.tail)
    }

    /// `2 failing · 1 running`, counted over the user's own pull requests.
    private var summary: String? {
      guard let authored = model.snapshot?.authored else { return nil }
      let failing = authored.count { $0.ci == .failing }
      let running = authored.count { $0.ci == .pending }
      var parts: [String] = []
      if failing > 0 { parts.append(L10n.format("%lld failing", failing)) }
      if running > 0 { parts.append(L10n.format("%lld running", running)) }
      if parts.isEmpty, !authored.isEmpty { parts.append(L10n.string("No failing checks")) }
      return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
  }

  private struct PullRequestRow: View {
    let model: PRMonitorModel
    let pullRequest: PullRequest
    let isUnread: Bool

    var body: some View {
      Button {
        model.open(pullRequest)
      } label: {
        HStack(spacing: 8) {
          ciIcon
          if isUnread {
            Circle()
              .fill(.blue)
              .frame(width: 6, height: 6)
              .accessibilityElement()
              .accessibilityLabel(L10n.string("New"))
          }
          Text(pullRequest.title)
            .lineLimit(1)
            .truncationMode(.tail)
            .layoutPriority(1)
            .help(pullRequest.title)
          Spacer(minLength: 0)
          Text(pullRequest.ref.id)
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: 220, alignment: .trailing)
            .help(pullRequest.ref.id)
          if pullRequest.isDraft {
            badge(L10n.string("Draft"), color: .secondary)
          }
          if pullRequest.hasConflicts {
            badge(L10n.string("Conflicts"), color: .orange)
          }
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
    }

    private var ciIcon: some View {
      Image(systemName: ciSymbol)
        .foregroundStyle(ciColor)
        .imageScale(.small)
        .accessibilityLabel(ciLabel)
    }

    private func badge(_ text: String, color: some ShapeStyle) -> some View {
      Text(text)
        .font(.caption2.weight(.medium))
        .foregroundStyle(color)
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 6)
        .padding(.vertical, 1)
        .overlay(Capsule().strokeBorder(color.opacity(0.6)))
    }

    private var ciSymbol: String {
      switch pullRequest.ci {
      case .failing: "xmark.octagon.fill"
      case .pending: "clock.fill"
      case .passing: "checkmark.circle.fill"
      case .none: "circle.dashed"
      }
    }

    private var ciColor: AnyShapeStyle {
      switch pullRequest.ci {
      case .failing: AnyShapeStyle(.red)
      case .pending: AnyShapeStyle(.orange)
      case .passing: AnyShapeStyle(.green)
      case .none: AnyShapeStyle(.secondary)
      }
    }

    private var ciLabel: String {
      switch pullRequest.ci {
      case .failing: L10n.string("CI failing")
      case .pending: L10n.string("CI running")
      case .passing: L10n.string("CI passing")
      case .none: L10n.string("no checks")
      }
    }
  }
#endif
