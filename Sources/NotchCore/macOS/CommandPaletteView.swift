#if os(macOS)
  import AppKit
  import SwiftUI

  struct SpecularSheenBorder: View, Animatable {
    nonisolated static let halfWidth: CGFloat = 0.24

    nonisolated var progress: CGFloat
    nonisolated var opacity: Double

    nonisolated var animatableData: AnimatablePair<CGFloat, Double> {
      get { AnimatablePair(progress, opacity) }
      set {
        progress = newValue.first
        opacity = newValue.second
      }
    }

    nonisolated static func gradientStops(
      for progress: CGFloat, peakOpacity: Double
    ) -> [Gradient.Stop] {
      let clampedPeak = peakOpacity.isFinite ? min(max(peakOpacity, 0), 1) : 0
      let safeProgress = progress.isFinite ? progress : -1
      let rawLocations: [CGFloat] = [
        0,
        safeProgress - halfWidth,
        safeProgress,
        safeProgress + halfWidth,
        1,
      ]
      return rawLocations.map { raw in
        let location = min(max(raw, 0), 1)
        let distance = abs(Double(location - safeProgress))
        let intensity = max(0, 1 - distance / Double(halfWidth))
        return Gradient.Stop(color: .white.opacity(clampedPeak * intensity), location: location)
      }
    }

    var body: some View {
      Capsule()
        .strokeBorder(
          LinearGradient(
            stops: Self.gradientStops(for: progress, peakOpacity: opacity),
            startPoint: .leading,
            endPoint: .trailing
          ),
          lineWidth: 1.5
        )
    }
  }

  struct CommandPaletteView: View {
    let hub: NotchHub
    let geometry: NotchGeometry
    let searchNamespace: Namespace.ID

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var rowSelectionNamespace
    @State private var query = ""
    @State private var selection = 0
    @State private var focusPulse = false
    @State private var sheenProgress: CGFloat = -0.35
    @State private var sheenOpacity: Double = 0
    @State private var showSheen = false
    @State private var bloomOpacity: Double = 0
    @State private var sheenTask: Task<Void, Never>?
    @State private var hasRevealedRows = false
    @FocusState private var isQueryFocused: Bool

    var body: some View {
      let results = hub.searchCommands(query)
      let activeSelection = results.isEmpty ? 0 : min(selection, results.count - 1)
      VStack(spacing: 8) {
        searchCapsule(results: results, activeSelection: activeSelection)
        resultList(results, activeSelection: activeSelection)
      }
      .padding(.top, geometry.style == .notch ? geometry.obscuredHeight + 10 : 12)
      .padding(.horizontal, 16)
      .background(alignment: .top) {
        if !reduceMotion, bloomOpacity > 0 {
          Capsule()
            .fill(Color.accentColor.opacity(bloomOpacity))
            .frame(height: 52)
            .padding(.horizontal, 28)
            .blur(radius: 22)
            .offset(y: geometry.style == .notch ? geometry.obscuredHeight + 1 : 3)
            .allowsHitTesting(false)
        }
      }
      .clipped()
      .onExitCommand { hub.host.collapse() }
      .onAppear {
        isQueryFocused = true
        beginEntranceEffects()
      }
      .onChange(of: reduceMotion) { _, isReduced in
        if isReduced {
          cancelEntranceEffects()
          hasRevealedRows = true
        }
      }
      .onChange(of: isQueryFocused) { _, focused in
        guard !reduceMotion, sheenTask == nil else { return }
        withAnimation(.easeOut(duration: 0.22)) {
          bloomOpacity = focused ? 0.06 : 0
        }
      }
      .onDisappear {
        cancelEntranceEffects()
      }
      .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) {
        if $0.object is NotchPanel {
          isQueryFocused = true
        }
      }
      .onChange(of: query) { selection = 0 }
      .onChange(of: results.count) { selection = activeSelection }
    }

    private func searchCapsule(
      results: [RegisteredCommand],
      activeSelection: Int
    ) -> some View {
      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass")
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(isQueryFocused ? .primary : .secondary)
          .symbolEffect(.bounce, value: focusPulse)
          .matchedGeometryEffect(
            id: "searchGlyph", in: searchNamespace, properties: .position
          )
        TextField(NotchStrings.string("Search commands"), text: $query)
          .textFieldStyle(.plain)
          .font(.system(size: 15, weight: .medium))
          .focused($isQueryFocused)
          .onSubmit { perform(at: activeSelection, in: results) }
          .onKeyPress(.downArrow) { moveSelection(by: 1, count: results.count) }
          .onKeyPress(.upArrow) { moveSelection(by: -1, count: results.count) }
        HStack(spacing: 6) {
          if !query.isEmpty {
            Button {
              NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
              withAnimation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.8)) {
                query = ""
              }
              isQueryFocused = true
            } label: {
              Image(systemName: "xmark.circle.fill")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
                .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(NotchStrings.string("Clear search"))
            .transition(reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
          }
          dismissButton
        }
        .animation(
          reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.8),
          value: query.isEmpty
        )
      }
      .padding(.horizontal, 12)
      .frame(height: 34)
      .background {
        ZStack {
          Capsule()
            .fill(
              LinearGradient(
                colors: [.white.opacity(0.14), .white.opacity(0.08)],
                startPoint: .top,
                endPoint: .bottom
              )
            )
            .strokeBorder(.white.opacity(isQueryFocused ? 0.22 : 0.16), lineWidth: 1)
          if !reduceMotion, showSheen {
            SpecularSheenBorder(progress: sheenProgress, opacity: sheenOpacity)
              .allowsHitTesting(false)
          }
        }
        .matchedGeometryEffect(id: "searchPill", in: searchNamespace)
      }
    }

    @ViewBuilder private var dismissButton: some View {
      if hub.host.openedCommandPaletteFromExpanded {
        Button {
          NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
          withAnimation(reduceMotion ? nil : .notchSearchMorph) {
            hub.host.dismissCommandPalette()
          }
        } label: {
          Image(systemName: "arrow.uturn.backward")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(width: 20, height: 20)
            .background(.white.opacity(0.12), in: .capsule)
            .overlay {
              Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 1)
            }
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(NotchStrings.string("Back to plugins"))
        .help(NotchStrings.string("Back to plugins"))
      } else {
        Button {
          NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
          withAnimation(reduceMotion ? nil : .notchCollapse) {
            hub.host.collapse()
          }
        } label: {
          Text(verbatim: "esc")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .frame(height: 20)
            .background(.white.opacity(0.10), in: .capsule)
            .overlay {
              Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 1)
            }
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(NotchStrings.string("Close"))
      }
    }

    @ViewBuilder private func resultList(
      _ results: [RegisteredCommand],
      activeSelection: Int
    ) -> some View {
      if results.isEmpty {
        VStack(spacing: 8) {
          Image(systemName: "magnifyingglass")
            .font(.title2.weight(.light))
            .foregroundStyle(.tertiary)
          Text(NotchStrings.string("No matching commands"))
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 16)
      } else {
        ScrollViewReader { scroll in
          ScrollView {
            LazyVStack(spacing: 2) {
              ForEach(Array(results.enumerated()), id: \.element.id) { index, result in
                row(for: result, index: index, isSelected: index == activeSelection) {
                  perform(at: index, in: results)
                }
                .id(result.id)
              }
            }
            .animation(
              reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.82),
              value: activeSelection
            )
            .animation(
              reduceMotion ? nil : (hasRevealedRows ? .easeOut(duration: 0.14) : nil),
              value: results.map(\.id)
            )
          }
          .scrollIndicators(.never)
          // Rows run to the edge of the notch, so that a cut-off one shows there is more to scroll.
          .contentMargins(.bottom, 16, for: .scrollContent)
          .clipped()
          .onChange(of: activeSelection) {
            if results.indices.contains(activeSelection) {
              withAnimation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.82)) {
                scroll.scrollTo(results[activeSelection].id)
              }
            }
          }
        }
      }
    }

    private func row(
      for result: RegisteredCommand,
      index: Int,
      isSelected: Bool,
      action: @escaping () -> Void
    ) -> some View {
      let isRevealed = reduceMotion || hasRevealedRows || index >= 8
      return Button(action: action) {
        HStack(spacing: 10) {
          Image(systemName: result.command.systemImage)
            .font(.footnote.weight(.medium))
            .foregroundStyle(isSelected ? .primary : .secondary)
            .frame(width: 24, height: 24)
            .background(
              Color.accentColor.opacity(isSelected ? 0.28 : 0.08),
              in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
          Text(result.command.title)
            .font(.subheadline.weight(isSelected ? .medium : .regular))
            .foregroundStyle(isSelected ? .primary : .secondary)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
          if isSelected {
            Text(verbatim: "↩")
              .font(.caption2.weight(.semibold))
              .foregroundStyle(.secondary)
              .padding(.horizontal, 6)
              .padding(.vertical, 2)
              .background(.white.opacity(0.14), in: .capsule)
              .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.85)))
          }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background {
          if isSelected {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
              .fill(.white.opacity(0.14))
              .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                  .strokeBorder(.white.opacity(0.14), lineWidth: 1)
              }
              .matchedGeometryEffect(id: "activeRow", in: rowSelectionNamespace)
          }
        }
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .opacity(isRevealed ? 1 : 0)
      .offset(y: isRevealed ? 0 : 8)
      .scaleEffect(isRevealed ? 1.0 : 0.97)
      .animation(
        reduceMotion
          ? nil
          : .spring(response: 0.34, dampingFraction: 0.82).delay(Double(min(index, 7)) * 0.020),
        value: hasRevealedRows
      )
      .onHover { inside in
        if inside, selection != index {
          selection = index
        }
      }
      .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func beginEntranceEffects() {
      guard !reduceMotion else {
        hasRevealedRows = true
        return
      }
      sheenTask?.cancel()
      sheenProgress = -0.35
      sheenOpacity = 1.0
      showSheen = true
      bloomOpacity = 0
      sheenTask = Task { @MainActor in
        await Task.yield()
        guard !Task.isCancelled else { return }
        focusPulse = true
        hasRevealedRows = true
        withAnimation(.easeInOut(duration: 0.55)) {
          sheenProgress = 1.35
        }
        withAnimation(.easeOut(duration: 0.22)) {
          bloomOpacity = 0.22
        }
        try? await Task.sleep(for: .milliseconds(220))
        guard !Task.isCancelled else { return }
        withAnimation(.easeOut(duration: 0.45)) {
          bloomOpacity = isQueryFocused ? 0.06 : 0
        }
        try? await Task.sleep(for: .milliseconds(330))
        guard !Task.isCancelled else { return }
        withAnimation(.easeOut(duration: 0.18)) {
          sheenOpacity = 0
        }
        try? await Task.sleep(for: .milliseconds(180))
        guard !Task.isCancelled else { return }
        showSheen = false
        sheenTask = nil
      }
    }

    private func cancelEntranceEffects() {
      sheenTask?.cancel()
      sheenTask = nil
      if sheenOpacity != 0 {
        sheenOpacity = 0
      }
      if showSheen {
        showSheen = false
      }
      if bloomOpacity != 0 {
        bloomOpacity = 0
      }
    }

    private func moveSelection(by offset: Int, count: Int) -> KeyPress.Result {
      guard count > 0 else { return .ignored }
      let current = min(selection, count - 1)
      let next = min(max(current + offset, 0), count - 1)
      if next != current {
        selection = next
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
      }
      return .handled
    }

    private func perform(at index: Int, in results: [RegisteredCommand]) {
      guard results.indices.contains(index) else { return }
      NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
      hub.host.collapse()
      hub.commands.perform(results[index].id)
    }
  }
#endif
