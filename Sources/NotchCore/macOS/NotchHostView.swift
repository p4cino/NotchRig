#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  /// Root of the notch window's content.
  struct NotchHostView: View {
    let hub: NotchHub

    var body: some View {
      Group {
        switch hub.host.mode {
        case .compact:
          CompactNotchView(
            activities: hub.activities.visible,
            obscuredWidth: hub.geometry?.obscuredWidth ?? 0
          )
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .contentShape(.rect)
          .onTapGesture { hub.host.expand() }
        case .expanded:
          ExpandedNotchView(hub: hub)
            .padding(.top, hub.geometry?.obscuredHeight ?? 0)
        case .commandPalette:
          CommandPaletteView(hub: hub)
            .padding(.top, hub.geometry?.obscuredHeight ?? 0)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  /// Shows the leading activity left of the camera housing and the others right of it.
  private struct CompactNotchView: View {
    let activities: [PublishedActivity]
    let obscuredWidth: CGFloat

    var body: some View {
      if let primary = activities.first?.activity {
        HStack(spacing: 0) {
          LiveActivityLabel(activity: primary)
            .frame(maxWidth: .infinity, alignment: .leading)
          Color.clear.frame(width: obscuredWidth)
          HStack(spacing: 8) {
            let others = activities.dropFirst()
            ForEach(others) { item in
              if others.count == 1 {
                LiveActivityLabel(activity: item.activity)
              } else {
                Image(systemName: item.activity.systemImage)
                  .accessibilityLabel(item.activity.title)
              }
            }
          }
          .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .font(.caption)
        .padding(.horizontal, 10)
      }
    }
  }

  private struct LiveActivityLabel: View {
    let activity: LiveActivity

    var body: some View {
      HStack(spacing: 4) {
        Image(systemName: activity.systemImage)
          .accessibilityLabel(activity.title)
        content
          .monospacedDigit()
          .lineLimit(1)
      }
      .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var content: some View {
      switch activity.content {
      case .text(let text):
        Text(text)
      case .progress(let fraction):
        Text(fraction, format: .percent.precision(.fractionLength(0)))
      case .countdown(let interval):
        Text(timerInterval: interval, countsDown: true)
      case .elapsed(let start):
        Text(timerInterval: start...Date.distantFuture, countsDown: false)
      }
    }
  }

  private struct ExpandedNotchView: View {
    let hub: NotchHub

    var body: some View {
      VStack(spacing: 12) {
        HStack {
          ForEach(activeEntries) { entry in
            tab(for: entry)
          }
          Spacer()
          ForEach(hub.activities.ranked) { item in
            LiveActivityLabel(activity: item.activity)
              .font(.caption)
          }
          Button("Command Palette", systemImage: "magnifyingglass") {
            hub.host.openCommandPalette()
          }
          .labelStyle(.iconOnly)
        }
        .buttonStyle(.borderless)

        selectedContent
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      .padding(16)
    }

    private var activeEntries: [PluginRegistry.Entry] {
      hub.plugins.entries.filter { $0.state == .active }
    }

    private func tab(for entry: PluginRegistry.Entry) -> some View {
      let isSelected = entry.id == hub.expandedPlugin
      return Button(entry.manifest.name, systemImage: entry.manifest.systemImage) {
        hub.host.selectedPlugin = entry.id
      }
      .foregroundStyle(isSelected ? .primary : .secondary)
      .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private var selectedContent: some View {
      if let entry = activeEntries.first(where: { $0.id == hub.expandedPlugin }) {
        if let view = hub.plugins.activePlugin(entry.id)?.makeExpandedView() {
          view.id(entry.id)
        } else {
          Text(entry.manifest.summary)
            .foregroundStyle(.secondary)
        }
      } else {
        ContentUnavailableView(
          "No Active Plugins",
          systemImage: "puzzlepiece.extension",
          description: Text("Turn plugins on in Settings › Plugins.")
        )
      }
    }
  }
#endif
