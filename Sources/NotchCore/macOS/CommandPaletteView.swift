#if os(macOS)
  import AppKit
  import SwiftUI

  struct CommandPaletteView: View {
    let hub: NotchHub

    @State private var query = ""
    @State private var selection = 0
    @FocusState private var isQueryFocused: Bool

    var body: some View {
      let results = hub.searchCommands(query)
      let activeSelection = results.isEmpty ? 0 : min(selection, results.count - 1)
      VStack(spacing: 8) {
        TextField(NotchStrings.string("Search commands"), text: $query)
          .textFieldStyle(.plain)
          .font(.title3)
          .focused($isQueryFocused)
          .onSubmit { perform(at: activeSelection, in: results) }
          .onKeyPress(.downArrow) { moveSelection(by: 1, count: results.count) }
          .onKeyPress(.upArrow) { moveSelection(by: -1, count: results.count) }
        Divider()
        resultList(results, activeSelection: activeSelection)
      }
      .padding([.top, .horizontal], 16)
      .onExitCommand { hub.host.collapse() }
      .onAppear { isQueryFocused = true }
      .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) {
        if $0.object is NotchPanel {
          isQueryFocused = true
        }
      }
      .onChange(of: query) { selection = 0 }
      .onChange(of: results.count) { selection = activeSelection }
    }

    @ViewBuilder private func resultList(
      _ results: [RegisteredCommand],
      activeSelection: Int
    ) -> some View {
      if results.isEmpty {
        Text(NotchStrings.string("No matching commands"))
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollViewReader { scroll in
          ScrollView {
            LazyVStack(spacing: 2) {
              ForEach(Array(results.enumerated()), id: \.element.id) { index, result in
                row(for: result, isSelected: index == activeSelection) {
                  perform(at: index, in: results)
                }
              }
            }
          }
          .scrollIndicators(.never)
          // Rows run to the edge of the notch, so that a cut-off one shows there is more to scroll.
          .contentMargins(.bottom, 16, for: .scrollContent)
          .onChange(of: activeSelection) {
            if results.indices.contains(activeSelection) {
              scroll.scrollTo(results[activeSelection].id)
            }
          }
        }
      }
    }

    private func row(
      for result: RegisteredCommand,
      isSelected: Bool,
      action: @escaping () -> Void
    ) -> some View {
      Button(action: action) {
        Label(result.command.title, systemImage: result.command.systemImage)
          .labelReservedIconWidth(18)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 8)
          .padding(.vertical, 4.5)
          .background(
            isSelected ? AnyShapeStyle(.selection) : AnyShapeStyle(.clear),
            in: .rect(cornerRadius: 6)
          )
          .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func moveSelection(by offset: Int, count: Int) -> KeyPress.Result {
      guard count > 0 else { return .ignored }
      let current = min(selection, count - 1)
      selection = min(max(current + offset, 0), count - 1)
      return .handled
    }

    private func perform(at index: Int, in results: [RegisteredCommand]) {
      guard results.indices.contains(index) else { return }
      hub.host.collapse()
      hub.commands.perform(results[index].id)
    }
  }
#endif
