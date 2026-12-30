#if os(macOS)
  import DevHubCore
  import SwiftUI

  struct JiraView: View {
    @Bindable var model: JiraModel

    var body: some View {
      VStack(spacing: 8) {
        controls
        if let notice = model.notice {
          Text(notice)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(2)
        }
        content
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      .onAppear(perform: model.refreshIfNeeded)
    }

    private var controls: some View {
      HStack {
        // Segments rather than menus: opening a menu would move the pointer off the notch and
        // collapse it.
        Picker(L10n.string("Mode"), selection: $model.configuration.mode) {
          ForEach(WorkflowMode.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        if !model.runners.isEmpty {
          Picker(L10n.string("Runner"), selection: runner) {
            ForEach(model.runners) { Text($0.name).tag(Optional($0.id)) }
          }
        }
        Spacer(minLength: 0)
        Button(L10n.string("Refresh"), systemImage: "arrow.clockwise", action: model.refresh)
          .labelStyle(.iconOnly)
          .disabled(model.state == .loading)
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .controlSize(.small)
    }

    private var runner: Binding<String?> {
      Binding {
        model.selectedRunner?.id
      } set: {
        model.configuration.runnerID = $0
      }
    }

    @ViewBuilder private var content: some View {
      if case .failed(let reason) = model.state {
        message(reason, systemImage: "exclamationmark.triangle")
      } else if !model.tickets.isEmpty {
        ScrollView {
          LazyVStack(spacing: 4) {
            ForEach(model.tickets) { TicketRow(model: model, ticket: $0) }
          }
        }
      } else if model.state == .loading {
        ProgressView().controlSize(.small)
      } else if model.configuration.account == nil {
        message(JiraError.notConfigured.description, systemImage: "gearshape")
      } else {
        message(L10n.string("No tickets match your filter."), systemImage: "checkmark.circle")
      }
    }

    private func message(_ text: String, systemImage: String) -> some View {
      Label(text, systemImage: systemImage)
        .foregroundStyle(.secondary)
    }
  }

  private struct TicketRow: View {
    let model: JiraModel
    let ticket: JiraTicket

    var body: some View {
      let obstacle = model.runObstacle(to: ticket.key)
      HStack(spacing: 8) {
        if let url = model.browseURL(for: ticket.key) {
          Link(ticket.key.description, destination: url)
            .font(.caption.monospaced())
        }
        Text(ticket.summary)
          .lineLimit(1)
          .help(ticket.summary)
        Spacer(minLength: 0)
        Text(model.status(of: ticket))
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
        Button(
          L10n.string("Run"),
          systemImage: obstacle?.isConfiguration == true ? "gearshape" : "play.fill"
        ) {
          model.run(ticket)
        }
        .controlSize(.small)
        .disabled(obstacle?.isBusy == true)
        .help(
          obstacle?.message
            ?? L10n.format(
              "Start %@ for %@", model.configuration.mode.title, ticket.key.description)
        )
      }
    }
  }
#endif
