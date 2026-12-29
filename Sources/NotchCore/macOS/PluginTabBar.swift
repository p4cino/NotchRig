#if os(macOS)
  import SwiftUI

  /// The plugins' tabs in one row that scrolls when it does not fit. Labels never wrap or shrink.
  struct PluginTabBar: View {
    let tabs: [NotchTab]
    let selection: String?
    let select: (NotchTab) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var namespace
    @State private var hasAppeared = false
    @State private var lastMeasuredContentWidth: CGFloat = 0
    @State private var settleTask: Task<Void, Never>?

    init(
      tabs: [NotchTab],
      selection: String?,
      select: @escaping (NotchTab) -> Void
    ) {
      self.tabs = tabs
      self.selection = selection
      self.select = select
    }

    var body: some View {
      let selectedIndex = selection.flatMap { id in tabs.firstIndex { $0.id == id } }
      let initialOverflow = ScrollOverflow.estimatedTabBar(
        tabWidths: tabs.map {
          ScrollOverflow.estimatedTabWidth(shortName: NotchStrings.string($0.shortName))
        },
        selectedIndex: selectedIndex,
        visibleWidth: 538
      )

      ScrollViewReader { proxy in
        FadingScrollRow(
          initialOverflow: initialOverflow,
          suppressAnimations: !hasAppeared,
          onGeometryChange: { contentWidth, _ in
            guard !hasAppeared, abs(contentWidth - lastMeasuredContentWidth) > 0.5 else { return }
            lastMeasuredContentWidth = contentWidth
            snapToSelection(proxy)
            settleTask?.cancel()
            settleTask = Task { @MainActor in
              await Task.yield()
              guard !Task.isCancelled else { return }
              snapToSelection(proxy)
              hasAppeared = true
            }
          }
        ) {
          HStack(spacing: 0) {
            ForEach(tabs) { tab in
              PluginTab(
                tab: tab,
                isSelected: tab.id == selection,
                namespace: namespace
              ) {
                select(tab)
              }
              .id(tab.id)
            }
          }
          .animation(hasAppeared ? animation : nil, value: selection)
        }
        .transaction { transaction in
          if !hasAppeared {
            transaction.animation = nil
          }
        }
        .onAppear {
          snapToSelection(proxy)
          if tabs.isEmpty {
            hasAppeared = true
          }
        }
        .onDisappear {
          settleTask?.cancel()
          settleTask = nil
        }
        // Brings a tab into view only when the selection changes, never as a sweep on open.
        .onChange(of: selection) { oldValue, newValue in
          guard oldValue != newValue, let newValue else { return }
          if hasAppeared {
            withAnimation(animation) {
              proxy.scrollTo(newValue, anchor: .center)
            }
          } else {
            snapToSelection(proxy)
          }
        }
      }
    }

    private func snapToSelection(_ proxy: ScrollViewProxy) {
      guard let selection else { return }
      var transaction = Transaction()
      transaction.disablesAnimations = true
      withTransaction(transaction) {
        proxy.scrollTo(selection, anchor: .center)
      }
    }

    private var animation: Animation? { reduceMotion ? nil : .notchTab }
  }

  private struct PluginTab: View {
    let tab: NotchTab
    let isSelected: Bool
    let namespace: Namespace.ID
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
      Button(action: action) {
        HStack(spacing: 4) {
          Image(systemName: tab.systemImage)
            .imageScale(.small)
          Text(NotchStrings.string(tab.shortName))
        }
        .font(.subheadline.weight(.medium))
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(isSelected ? .primary : .secondary)
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background {
          if isSelected {
            Capsule()
              .fill(.white.opacity(0.16))
              .strokeBorder(.white.opacity(0.12))
              .matchedGeometryEffect(id: "selection", in: namespace)
          } else {
            Capsule()
              .fill(.white.opacity(isHovered ? 0.07 : 0))
          }
        }
        .contentShape(.capsule)
      }
      .buttonStyle(.plain)
      .onHover { isHovered = $0 }
      .help(NotchStrings.string(tab.name))
      .accessibilityLabel(NotchStrings.string(tab.name))
      .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
  }

  /// A horizontally scrolling row that fades out on the sides where more content is hidden.
  struct FadingScrollRow<Content: View>: View {
    private struct ScrollGeometrySnapshot: Equatable, Sendable {
      let overflow: ScrollOverflow
      let contentWidth: CGFloat
      let visibleWidth: CGFloat
    }

    private let content: Content
    private let suppressAnimations: Bool
    private let onGeometryChange: ((CGFloat, CGFloat) -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var overflow: ScrollOverflow
    @State private var hasMeasured = false

    init(
      initialOverflow: ScrollOverflow = ScrollOverflow(),
      suppressAnimations: Bool = false,
      onGeometryChange: ((CGFloat, CGFloat) -> Void)? = nil,
      @ViewBuilder content: () -> Content
    ) {
      self.suppressAnimations = suppressAnimations
      self.onGeometryChange = onGeometryChange
      self.content = content()
      _overflow = State(initialValue: initialOverflow)
    }

    var body: some View {
      ScrollView(.horizontal, showsIndicators: false) {
        content
      }
      .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
      .onScrollGeometryChange(for: ScrollGeometrySnapshot.self) {
        let contentWidth = $0.contentSize.width
        let visibleWidth = $0.containerSize.width
        let offset = $0.contentOffset.x + $0.contentInsets.leading
        return ScrollGeometrySnapshot(
          overflow: ScrollOverflow(
            offset: offset,
            contentWidth: contentWidth,
            visibleWidth: visibleWidth),
          contentWidth: contentWidth,
          visibleWidth: visibleWidth)
      } action: { _, newValue in
        if newValue.contentWidth > 0 && newValue.visibleWidth > 0 {
          onGeometryChange?(newValue.contentWidth, newValue.visibleWidth)
        }
        let shouldAnimate = hasMeasured && !suppressAnimations && !reduceMotion
        hasMeasured = true
        guard newValue.overflow != overflow else { return }
        if shouldAnimate {
          withAnimation(.easeOut(duration: 0.15)) {
            overflow = newValue.overflow
          }
        } else {
          var transaction = Transaction()
          transaction.disablesAnimations = true
          withTransaction(transaction) {
            overflow = newValue.overflow
          }
        }
      }
      .mask {
        HStack(spacing: 0) {
          fade(isActive: overflow.leading, from: .leading, to: .trailing)
          Color.black
          fade(isActive: overflow.trailing, from: .trailing, to: .leading)
        }
      }
    }

    private func fade(isActive: Bool, from start: UnitPoint, to end: UnitPoint) -> some View {
      LinearGradient(
        colors: [.black.opacity(isActive ? 0 : 1), .black], startPoint: start, endPoint: end
      )
      .frame(width: 24)
    }
  }
#endif
