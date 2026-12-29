#if os(macOS)
  import SwiftUI

  /// Mentions and status in two segments. The view only reports that it appeared and
  /// disappeared; the model decides whether that means polling.
  struct SlackView: View {
    let model: SlackModel
    @State private var section = Section.mentions

    enum Section: String, CaseIterable {
      case mentions
      case status

      var title: String {
        switch self {
        case .mentions: L10n.string("Mentions")
        case .status: L10n.string("Status")
        }
      }
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        header
        if let notice = model.notice {
          Text(notice)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
        }
        content
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      }
      .onAppear(perform: model.tabDidAppear)
      .onDisappear(perform: model.tabDidDisappear)
    }

    private var header: some View {
      HStack(spacing: 8) {
        // Segments rather than a menu: opening a menu would move the pointer off the notch and
        // collapse it.
        Picker(L10n.string("Section"), selection: $section) {
          ForEach(Section.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        if model.unreadCount > 0 {
          Text(L10n.format("%lld unread", model.unreadCount))
            .font(.caption.weight(.semibold))
            .foregroundStyle(.tint)
            .lineLimit(1)
        }
        Spacer(minLength: 0)
        if model.status == .loading { ProgressView().controlSize(.small) }
        Button(L10n.string("Refresh"), systemImage: "arrow.clockwise", action: model.refresh)
          .labelStyle(.iconOnly)
          .controlSize(.small)
          .disabled(!model.configuration.hasToken)
      }
      .controlSize(.small)
    }

    @ViewBuilder private var content: some View {
      if !model.configuration.hasToken {
        Label(
          L10n.string("Save a Slack user token in Settings › Plugins."), systemImage: "gearshape"
        )
        .font(.callout)
        .foregroundStyle(.secondary)
        .lineLimit(1)
      } else {
        switch section {
        case .mentions: MentionList(model: model)
        case .status: StatusPanel(model: model)
        }
      }
    }
  }

  private struct MentionList: View {
    let model: SlackModel

    var body: some View {
      if case .failed(let reason) = model.status, model.mentions.isEmpty {
        Label(reason, systemImage: "exclamationmark.triangle")
          .font(.callout)
          .foregroundStyle(.secondary)
          .lineLimit(2)
      } else if model.mentions.isEmpty {
        if model.status == .loading || model.status == .idle {
          ProgressView().controlSize(.small)
        } else {
          Label(
            L10n.string("No recent mentions or direct messages."), systemImage: "checkmark.circle"
          )
          .font(.callout)
          .foregroundStyle(.secondary)
        }
      } else {
        ScrollView(.vertical) {
          LazyVStack(alignment: .leading, spacing: 6) {
            ForEach(model.mentions) { MentionRow(model: model, mention: $0) }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
  }

  private struct MentionRow: View {
    let model: SlackModel
    let mention: SlackMention

    var body: some View {
      let unread = model.isUnread(mention)
      HStack(alignment: .top, spacing: 6) {
        Circle()
          .fill(unread ? Color.accentColor : Color.clear)
          .frame(width: 6, height: 6)
          .padding(.top, 5)
        VStack(alignment: .leading, spacing: 1) {
          HStack(spacing: 4) {
            // Verbatim: text from Slack is never interpreted as Markdown.
            Text(verbatim: mention.location)
              .lineLimit(1)
            Text(verbatim: "·")
            Text(verbatim: model.authorName(of: mention))
              .lineLimit(1)
            Spacer(minLength: 0)
            Text(verbatim: SlackText.relativeTime(from: mention.date, now: Date()))
              .lineLimit(1)
          }
          .font(.caption.weight(unread ? .semibold : .regular))
          .foregroundStyle(.secondary)
          Text(verbatim: mention.preview)
            .font(.callout)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
        if let url = mention.permalink {
          // Opens in the browser only when clicked.
          Link(destination: url) { Image(systemName: "arrow.up.right.square") }
            .help(L10n.string("Open in Slack"))
            .controlSize(.small)
        }
      }
    }
  }

  private struct StatusPanel: View {
    let model: SlackModel

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        if model.configuration.presets.isEmpty {
          Text(L10n.string("Add status presets in Settings › Plugins."))
            .font(.caption)
            .foregroundStyle(.secondary)
        } else {
          ScrollView(.vertical) {
            LazyVGrid(
              columns: [GridItem(.adaptive(minimum: 130), spacing: 6, alignment: .leading)],
              alignment: .leading, spacing: 6
            ) {
              ForEach(model.configuration.presets) { preset in
                Button {
                  model.apply(preset)
                } label: {
                  Text(verbatim: "\(preset.name.isEmpty ? preset.text : preset.name)")
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                }
                .help(preset.text)
              }
            }
          }
        }
        HStack(spacing: 8) {
          Button(L10n.string("Clear status"), action: model.clearStatus)
          Spacer(minLength: 0)
          Picker(
            L10n.string("Presence"),
            selection: Binding(get: { model.presence }, set: { model.setPresence($0) })
          ) {
            Text(L10n.string("Auto")).tag(SlackPresence.auto)
            Text(L10n.string("Away")).tag(SlackPresence.away)
          }
          .pickerStyle(.segmented)
          .labelsHidden()
          .fixedSize()
        }
      }
      .controlSize(.small)
      .disabled(model.isBusy)
    }
  }
#endif
