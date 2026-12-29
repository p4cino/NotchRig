#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  /// Expanded notch tab view sized cleanly for the `608×192 pt` notch surface.
  ///
  /// Uses a pinned header and footer with a vertically scrolling results list in the middle.
  struct LauncherView: View {
    @Bindable var model: LauncherModel

    var body: some View {
      VStack(alignment: .leading, spacing: 6) {
        header
        resultsArea
        footer
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: Pinned Header

    private var header: some View {
      HStack(spacing: 6) {
        Button {
          model.presentLauncher()
        } label: {
          Label(L10n.string("Open Launcher"), systemImage: "magnifyingglass")
        }
        .buttonStyle(.notchProminent)

        Button {
          model.presentAddSnippet()
        } label: {
          Label(L10n.string("Snippet"), systemImage: "text.badge.plus")
        }
        .buttonStyle(.notch)

        Button(L10n.string("Refresh Apps"), systemImage: "arrow.clockwise") {
          model.refreshApplications()
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.notch)
        .help(L10n.string("Refresh installed applications"))

        Spacer(minLength: 4)

        if !model.query.isEmpty {
          Text(model.query)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .frame(maxWidth: 130, alignment: .trailing)
          Button(L10n.string("Clear"), systemImage: "xmark.circle.fill") {
            model.query = ""
          }
          .labelStyle(.iconOnly)
          .buttonStyle(.borderless)
          .foregroundStyle(.secondary)
        }
      }
      .controlSize(.small)
    }

    // MARK: Scrollable Body

    @ViewBuilder
    private var resultsArea: some View {
      if model.results.isEmpty {
        Text(emptyMessage)
          .font(.caption)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView(.vertical) {
          LazyVStack(spacing: 2) {
            ForEach(Array(model.results.enumerated()), id: \.element.id) { index, item in
              Button {
                model.select(index: index)
                _ = model.activate(item, dismissAfter: false)
              } label: {
                HStack(spacing: 8) {
                  Image(systemName: item.systemImage)
                    .frame(width: 16)
                    .foregroundStyle(.secondary)
                  Text(item.title)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                  Text(item.subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                  Spacer(minLength: 6)
                  Text(item.kind.displayLabel)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                  index == model.selectedIndex ? Color.white.opacity(0.08) : Color.clear,
                  in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .contentShape(.rect)
              }
              .buttonStyle(.plain)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      }
    }

    // MARK: Pinned Footer

    private var footer: some View {
      HStack(spacing: 6) {
        if model.isLoadingApplications || model.fileSearchStatus == .searching {
          ProgressView().controlSize(.mini)
        }
        Text(footerMessage)
          .font(.caption2)
          .foregroundStyle(isFooterProblem ? .orange : .secondary)
          .lineLimit(1)
        Spacer(minLength: 4)
        Text(L10n.format("%lld results", model.results.count))
          .font(.caption2)
          .foregroundStyle(.tertiary)
      }
    }

    private var emptyMessage: String {
      if let message = model.fileSearchStatus.message { return message }
      if !model.query.isEmpty {
        return L10n.format("No matches for “%@”.", model.query)
      }
      return L10n.string(
        "Click Open Launcher to search apps, snippets, settings, and local files.")
    }

    private var footerMessage: String {
      if let error = model.snippetError { return error }
      if let message = model.fileSearchStatus.message { return message }
      if let status = model.statusMessage { return status }
      if !model.hasLoadedApplications {
        return L10n.string("Apps load on first search. Zero permissions requested at start.")
      }
      return LauncherFileSearchScope.shortHint
    }

    private var isFooterProblem: Bool {
      model.snippetError != nil || model.fileSearchStatus.message != nil
    }
  }
#endif
