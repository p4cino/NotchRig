#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  /// The plugins' tabs in one row that scrolls when it does not fit. Labels never wrap or shrink.
  struct PluginTabBar: View {
    let entries: [PluginRegistry.Entry]
    let selection: PluginID?
    let select: (PluginID) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var namespace
    @State private var scrollPosition: ScrollPosition
    @State private var hasAppeared = false

    init(
      entries: [PluginRegistry.Entry],
      selection: PluginID?,
      select: @escaping (PluginID) -> Void
    ) {
      self.entries = entries
      self.selection = selection
      self.select = select
      _scrollPosition = State(
        initialValue: selection.map { ScrollPosition(id: $0, anchor: .center) }
          ?? ScrollPosition(idType: PluginID.self))
    }

    var body: some View {
      FadingScrollRow(scrollPosition: $scrollPosition) {
        HStack(spacing: 0) {
          ForEach(entries) { entry in
            PluginTab(
              manifest: entry.manifest,
              isSelected: entry.id == selection,
              namespace: namespace
            ) {
              select(entry.id)
            }
            .id(entry.id)
          }
        }
        .scrollTargetLayout()
        .animation(hasAppeared ? animation : nil, value: selection)
      }
      .transaction { transaction in
        if !hasAppeared {
          transaction.animation = nil
        }
      }
      .onAppear {
        // Let the initial layout commit un-animated before enabling selection/scroll springs.
        Task { @MainActor in
          hasAppeared = true
        }
      }
      // Brings a tab into view only when the selection changes, never as a sweep on open.
      .onChange(of: selection) { oldValue, newValue in
        guard oldValue != newValue, let newValue else { return }
        withAnimation(hasAppeared ? animation : nil) {
          scrollPosition.scrollTo(id: newValue, anchor: .center)
        }
      }
    }

    private var animation: Animation? { reduceMotion ? nil : .notchTab }
  }

  private struct PluginTab: View {
    let manifest: PluginManifest
    let isSelected: Bool
    let namespace: Namespace.ID
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
      Button(action: action) {
        HStack(spacing: 4) {
          Image(systemName: manifest.systemImage)
            .imageScale(.small)
          Text(manifest.shortName)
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
      .help(manifest.name)
      .accessibilityLabel(manifest.name)
      .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
  }

  /// A horizontally scrolling row that fades out on the sides where more content is hidden.
  struct FadingScrollRow<Content: View>: View {
    private let content: Content
    private let scrollPosition: Binding<ScrollPosition>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var overflow = ScrollOverflow()
    @State private var hasMeasured = false

    init(
      scrollPosition: Binding<ScrollPosition>? = nil,
      @ViewBuilder content: () -> Content
    ) {
      self.scrollPosition = scrollPosition
      self.content = content()
    }

    var body: some View {
      ScrollView(.horizontal, showsIndicators: false) {
        content
      }
      .optionalScrollPosition(scrollPosition)
      .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
      .onScrollGeometryChange(for: ScrollOverflow.self) {
        ScrollOverflow(
          offset: $0.contentOffset.x + $0.contentInsets.leading,
          contentWidth: $0.contentSize.width,
          visibleWidth: $0.containerSize.width)
      } action: { _, newValue in
        if !hasMeasured {
          hasMeasured = true
          var transaction = Transaction()
          transaction.disablesAnimations = true
          withTransaction(transaction) {
            overflow = newValue
          }
        } else {
          overflow = newValue
        }
      }
      .mask {
        HStack(spacing: 0) {
          fade(isActive: overflow.leading, from: .leading, to: .trailing)
          Color.black
          fade(isActive: overflow.trailing, from: .trailing, to: .leading)
        }
      }
      .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: overflow)
    }

    private func fade(isActive: Bool, from start: UnitPoint, to end: UnitPoint) -> some View {
      LinearGradient(
        colors: [.black.opacity(isActive ? 0 : 1), .black], startPoint: start, endPoint: end
      )
      .frame(width: 24)
    }
  }

  extension View {
    @ViewBuilder
    fileprivate func optionalScrollPosition(_ position: Binding<ScrollPosition>?) -> some View {
      if let position {
        scrollPosition(position, anchor: .center)
      } else {
        self
      }
    }
  }
#endif
