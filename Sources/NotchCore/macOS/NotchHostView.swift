#if os(macOS)
  import AppKit
  import NotchPluginSDK
  import SwiftUI

  extension Animation {
    /// Expands the notch into its full panel or Command Palette.
    static let notchExpand = Animation.spring(
      response: 0.36, dampingFraction: 0.78, blendDuration: 0)
    /// Snaps the notch back to compact without lingering overshoot.
    static let notchCollapse = Animation.spring(
      response: 0.24, dampingFraction: 0.92, blendDuration: 0)
    /// Resizes the compact notch or switches between expanded modes.
    static let notchCompact = Animation.spring(
      response: 0.30, dampingFraction: 0.84, blendDuration: 0)
    /// Slides the active tab indicator and scrolls the selected tab into view.
    static let notchTab = Animation.spring(
      response: 0.26, dampingFraction: 0.86, blendDuration: 0)
    /// Morphs the search trigger capsule into the Command Palette search bar and back.
    static let notchSearchMorph = Animation.spring(
      response: 0.36, dampingFraction: 0.88, blendDuration: 0)
  }

  /// Root of the notch window's content. Draws the notch at its place on the window's canvas.
  struct NotchHostView: View {
    let hub: NotchHub

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var searchMorph
    @State private var lastMode: NotchHostModel.Mode = .compact

    var body: some View {
      if let geometry = hub.geometry, let presentation = hub.presentation {
        let (frame, canvas) = (presentation.frame, presentation.canvas)
        let earWidth = 2 * max(0, presentation.earRadius)
        content(geometry)
          .frame(width: frame.width, height: frame.height, alignment: .top)
          .clipShape(contentShape(presentation))
          .background {
            NotchBackground(presentation: presentation)
              .frame(width: frame.width + earWidth, height: frame.height)
          }
          .offset(x: frame.midX - canvas.midX, y: canvas.maxY - frame.maxY)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
          .animation(notchAnimation, value: presentation)
          .onAppear { lastMode = hub.host.mode }
          .onChange(of: hub.host.mode) { _, newMode in
            lastMode = newMode
          }
          .id(geometry.display.id)
      }
    }

    private var notchAnimation: Animation? {
      guard !reduceMotion else { return nil }
      switch (lastMode, hub.host.mode) {
      case (.compact, .expanded), (.compact, .commandPalette):
        return .notchExpand
      case (.expanded, .compact), (.commandPalette, .compact):
        return .notchCollapse
      case (.expanded, .commandPalette), (.commandPalette, .expanded):
        return .notchSearchMorph
      case (.compact, .compact),
        (.expanded, .expanded), (.commandPalette, .commandPalette):
        return .notchCompact
      }
    }

    /// Every mode is laid out at its final size and only revealed by the growing outline, so nothing
    /// reflows while the notch is animated.
    private func content(_ geometry: NotchGeometry) -> some View {
      let activities = hub.visibleActivities
      let expandedSize = geometry.expandedFrame(hasActivities: !activities.isEmpty).size
      let isPaletteMorph =
        (lastMode == .expanded && hub.host.mode == .commandPalette)
        || (lastMode == .commandPalette && hub.host.mode == .expanded)
      let paletteTransition: AnyTransition =
        isPaletteMorph ? .identity : AnyTransition.expandedNotch(reduceMotion: reduceMotion)
      return ZStack(alignment: .top) {
        switch hub.host.mode {
        case .compact:
          CompactNotchView(
            activities: activities,
            obscuredWidth: geometry.obscuredWidth,
            audioChannels: hub.audioChannels,
            performAction: { hub.performAction(of: $0) }
          )
          .frame(size: geometry.compactFrame(hasActivities: !activities.isEmpty).size)
          .contentShape(.rect)
          .onTapGesture { hub.host.expand() }
          .transition(.opacity)
        case .expanded:
          ExpandedNotchView(hub: hub, geometry: geometry, searchNamespace: searchMorph)
            .frame(size: expandedSize)
            .transition(paletteTransition)
        case .commandPalette:
          CommandPaletteView(hub: hub, geometry: geometry, searchNamespace: searchMorph)
            .frame(size: expandedSize)
            .transition(paletteTransition)
        }
      }
      .animation(notchAnimation, value: hub.host.mode)
    }

    private func contentShape(_ presentation: NotchPresentation) -> NotchShape {
      var shape = NotchShape(presentation)
      shape.earRadius = 0
      return shape
    }
  }

  extension View {
    fileprivate func frame(size: CGSize) -> some View {
      frame(width: size.width, height: size.height)
    }
  }

  private struct BlurTransitionModifier: ViewModifier {
    let radius: CGFloat

    func body(content: Content) -> some View {
      content.blur(radius: radius)
    }
  }

  extension AnyTransition {
    fileprivate static func expandedNotch(reduceMotion: Bool) -> AnyTransition {
      if reduceMotion {
        return .opacity
      }
      // Avoid scaling AppKit-backed ScrollViews: macOS pixel-aligns clipBounds in the scaled
      // coordinate space each frame, accumulating horizontal scroll drift in PluginTabBar and
      // ActivityRow during expand/collapse.
      return .asymmetric(
        insertion: .opacity
          .combined(
            with: .modifier(
              active: BlurTransitionModifier(radius: 6),
              identity: BlurTransitionModifier(radius: 0)
            )
          )
          .animation(.spring(response: 0.34, dampingFraction: 0.82)),
        removal: .opacity
          .animation(.easeOut(duration: 0.12)))
    }
  }

  /// Shows the leading activity left of the camera housing and the others right of it.
  private struct CompactNotchView: View {
    let activities: [PublishedActivity]
    let obscuredWidth: CGFloat
    let audioChannels: AudioLevelChannelRegistry
    let performAction: (PublishedActivity) -> Void

    private var isVisualizerActive: Bool {
      !audioChannels.isDisplaySleeping
        && !audioChannels.isScreenLocked
        && !audioChannels.isReduceMotionEnabled
    }

    var body: some View {
      if let primary = activities.first {
        HStack(spacing: 0) {
          content(of: primary)
            .frame(maxWidth: .infinity, alignment: .leading)
          Color.clear.frame(width: obscuredWidth)
          HStack(spacing: 8) {
            let others = activities.dropFirst()
            ForEach(others) { item in
              if others.count == 1 {
                content(of: item)
              } else {
                LiveActivityIcon(
                  systemImage: item.activity.systemImage,
                  thumbnailData: item.activity.thumbnailData,
                  title: item.activity.title
                )
              }
            }
          }
          .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .font(.caption)
        .padding(.horizontal, 10)
      }
    }

    /// An action replaces the icon, because a wing beside the camera housing cannot fit both.
    private func content(of item: PublishedActivity) -> some View {
      HStack(spacing: 6) {
        LiveActivityLabel(
          item: item,
          showsIcon: item.activity.action == nil,
          audioChannels: audioChannels,
          isVisualizerActive: isVisualizerActive
        )
        LiveActivityButton(activity: item.activity) { performAction(item) }
      }
    }
  }

  private struct LiveActivityButton: View {
    let activity: LiveActivity
    let perform: () -> Void

    var body: some View {
      if let action = activity.action {
        // Drawn by hand: a prominent system button turns gray while its window is not key, and the
        // notch is key only for the Command Palette.
        Button(action: perform) {
          Text(action.title)
            .font(.caption.bold())
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(.tint, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("\(action.title), \(activity.title)")
      }
    }
  }

  private struct LiveActivityLabel: View {
    let item: PublishedActivity
    var showsIcon = true
    var audioChannels: AudioLevelChannelRegistry?
    var isVisualizerActive = false

    var body: some View {
      let isAudioVisualizer: Bool =
        if case .audioVisualizer = item.activity.content { true } else { false }
      HStack(spacing: 4) {
        if showsIcon {
          LiveActivityIcon(
            systemImage: item.activity.systemImage,
            thumbnailData: item.activity.thumbnailData,
            title: item.activity.title,
            isAccessibilityHidden: isAudioVisualizer
          )
        }
        content
          .monospacedDigit()
          .lineLimit(1)
      }
      .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var content: some View {
      switch item.activity.content {
      case .text(let text):
        Text(text)
      case .progress(let fraction):
        Text(fraction, format: .percent.precision(.fractionLength(0)))
      case .countdown(let interval):
        Text(timerInterval: interval, countsDown: true)
      case .elapsed(let start):
        Text(timerInterval: start...Date.distantFuture, countsDown: false)
      case .audioVisualizer(let spec):
        let sink: AudioLevelSink? =
          if case .live(let channelKey) = spec.source {
            audioChannels?.sink(key: channelKey, from: item.id.plugin)
          } else {
            nil
          }
        CompactVisualizerView(
          spec: spec,
          sink: sink,
          isActive: isVisualizerActive
        )
      }
    }
  }

  private struct ExpandedNotchView: View {
    let hub: NotchHub
    let geometry: NotchGeometry
    let searchNamespace: Namespace.ID

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
      let activities = hub.rankedActivities
      let tabs = hub.visibleTabs
      let activeTab = hub.activeTab
      VStack(spacing: 10) {
        if geometry.style == .notch {
          ActivityStrip(hub: hub, activities: activities, obscuredWidth: geometry.obscuredWidth)
            .frame(height: geometry.obscuredHeight)
            .transition(.opacity)
        }
        HStack(spacing: 8) {
          PluginTabBar(tabs: tabs, selection: activeTab?.id) { tab in
            hub.host.selectedPlugin = tab.preferredPluginID(
              selected: hub.host.selectedPlugin,
              topActivityPlugin: hub.rankedActivities.first?.id.plugin
            )
          }
          .transition(.opacity)
          SearchTriggerButton(
            searchNamespace: searchNamespace,
            reduceMotion: reduceMotion
          ) {
            hub.host.openCommandPalette()
          }
        }
        ZStack {
          selectedContent(activeTab: activeTab)
            .transition(.opacity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: activeTab?.id)
        .transition(.opacity)
        // Below the content rather than above it: a new activity must not move anything.
        if geometry.style == .pill, !activities.isEmpty {
          ActivityStrip(hub: hub, activities: activities, obscuredWidth: 0)
            .frame(height: 18)
            .transition(.opacity)
        }
      }
      .buttonStyle(.notch)
      .padding(.top, geometry.style == .notch ? 0 : 12)
      .padding([.horizontal, .bottom], 16)
    }

    @ViewBuilder private func selectedContent(activeTab: NotchTab?) -> some View {
      if !hub.host.fileDropChoices.isEmpty {
        FileDropChooserView(hub: hub, choices: hub.host.fileDropChoices)
      } else if let tab = activeTab {
        let entry = tab.members.first(where: { $0.id == hub.expandedPlugin }) ?? tab.members[0]
        if tab.members.count > 1 && tab.showsMemberPicker {
          VStack(spacing: 8) {
            TabMemberPicker(
              members: tab.members,
              selection: entry.id
            ) { member in
              hub.host.selectedPlugin = member.id
            }
            memberView(for: entry)
              .frame(maxWidth: .infinity, maxHeight: .infinity)
              .id(entry.id)
          }
          .id(tab.id)
        } else {
          memberView(for: entry)
            .id(tab.id)
        }
      } else if hub.plugins.entries.contains(where: { $0.state == .active })
        || hub.externalPlugins.hasRunningPlugin
      {
        ContentUnavailableView(
          NotchStrings.string("Hidden by Focus"),
          systemImage: "moon.fill",
          description: Text(
            NotchStrings.string("Your active Focus filter hides all enabled plugins."))
        )
      } else {
        ContentUnavailableView(
          NotchStrings.string("No Active Plugins"),
          systemImage: "puzzlepiece.extension",
          description: Text(NotchStrings.string("Turn plugins on in Settings › Plugins."))
        )
      }
    }

    @ViewBuilder private func memberView(for entry: PluginRegistry.Entry) -> some View {
      if let view = hub.plugins.activePlugin(entry.id)?.makeExpandedView() {
        view
      } else if let card = hub.externalPlugins.expandedCard(for: entry.id) {
        ExternalPluginExpandedCardView(
          card: card,
          performAction: { key in
            _ = hub.externalPlugins.performCommand(key: key, for: entry.id)
          }
        )
      } else {
        Text(entry.manifest.summary)
          .foregroundStyle(.secondary)
      }
    }
  }

  private struct TabMemberPicker: View {
    let members: [PluginRegistry.Entry]
    let selection: PluginID
    let select: (PluginRegistry.Entry) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var namespace

    var body: some View {
      FadingScrollRow {
        HStack(spacing: 2) {
          ForEach(members) { member in
            TabMemberPill(
              member: member,
              isSelected: member.id == selection,
              namespace: namespace
            ) {
              select(member)
            }
          }
        }
        .animation(reduceMotion ? nil : .notchTab, value: selection)
      }
      .frame(height: 22)
    }
  }

  private struct TabMemberPill: View {
    let member: PluginRegistry.Entry
    let isSelected: Bool
    let namespace: Namespace.ID
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
      Button(action: action) {
        HStack(spacing: 4) {
          Image(systemName: member.manifest.systemImage)
            .imageScale(.small)
          Text(member.manifest.shortName)
        }
        .font(.caption.weight(.medium))
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(isSelected ? .primary : .secondary)
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background {
          if isSelected {
            Capsule()
              .fill(.white.opacity(0.16))
              .strokeBorder(.white.opacity(0.12))
              .matchedGeometryEffect(id: "memberSelection", in: namespace)
          } else {
            Capsule()
              .fill(.white.opacity(isHovered ? 0.07 : 0))
          }
        }
        .contentShape(.capsule)
      }
      .buttonStyle(.plain)
      .onHover { isHovered = $0 }
      .help(member.manifest.name)
      .accessibilityLabel(member.manifest.name)
      .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
  }

  private struct ExternalPluginExpandedCardView: View {
    let card: ExternalPluginSupervisor.ExpandedCard
    let performAction: (String) -> Void

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        VStack(alignment: .leading, spacing: 2) {
          Text(card.title)
            .font(.headline)
            .lineLimit(1)
          if let subtitle = card.subtitle {
            Text(subtitle)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }

        if let progress = card.progress {
          VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
              Text(progress.label)
                .font(.caption.weight(.medium))
                .lineLimit(1)
              Spacer(minLength: 8)
              if let detail = progress.detail {
                Text(detail)
                  .font(.caption.monospacedDigit())
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
              }
            }
            ProgressView(value: min(max(progress.value, 0), 1))
              .controlSize(.small)
          }
        }

        if !card.rows.isEmpty {
          VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(card.rows.enumerated()), id: \.offset) { _, row in
              HStack(spacing: 6) {
                if let systemImage = row.systemImage {
                  Image(systemName: systemImage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 14)
                    .accessibilityHidden(true)
                }
                Text(row.label)
                  .font(.caption)
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
                Spacer(minLength: 8)
                Text(row.value)
                  .font(.caption.weight(.medium))
                  .monospacedDigit()
                  .lineLimit(1)
              }
            }
          }
        }

        if !card.body.isEmpty {
          ScrollView(.vertical) {
            Text(card.body)
              .font(.callout)
              .foregroundStyle(.secondary)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
        }

        if !card.actions.isEmpty {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
              ForEach(Array(card.actions.enumerated()), id: \.offset) { _, action in
                actionButton(for: action)
              }
            }
          }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .notchCard()
    }

    private func actionButton(for action: ExternalPluginMessage.CardAction) -> some View {
      let foreground: Color =
        switch action.style {
        case .prominent: .white
        case .destructive: .red
        case .default: .primary
        }
      let fill: AnyShapeStyle =
        switch action.style {
        case .prominent: AnyShapeStyle(.tint)
        case .destructive: AnyShapeStyle(Color.red.opacity(0.20))
        case .default: AnyShapeStyle(Color.white.opacity(0.12))
        }
      let stroke: Color =
        switch action.style {
        case .prominent: .clear
        case .destructive: .red.opacity(0.35)
        case .default: .white.opacity(0.18)
        }

      return Button {
        performAction(action.commandKey)
      } label: {
        HStack(spacing: 5) {
          if let systemImage = action.systemImage {
            Image(systemName: systemImage)
              .font(.caption.weight(.semibold))
              .accessibilityHidden(true)
          }
          Text(action.title)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(fill, in: .capsule)
        .overlay {
          Capsule().strokeBorder(stroke, lineWidth: 1)
        }
        .contentShape(.capsule)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(action.title)
    }
  }

  private struct SearchTriggerButton: View {
    let searchNamespace: Namespace.ID
    let reduceMotion: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
      Button {
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        withAnimation(reduceMotion ? nil : .notchSearchMorph) {
          action()
        }
      } label: {
        Image(systemName: "magnifyingglass")
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(isHovered ? .primary : .secondary)
      }
      .buttonStyle(
        SearchTriggerButtonStyle(
          searchNamespace: searchNamespace,
          isHovered: isHovered,
          reduceMotion: reduceMotion
        )
      )
      .onHover { isHovered = $0 }
      .accessibilityLabel(NotchStrings.string("Command Palette"))
      .help(NotchStrings.string("Command Palette"))
    }
  }

  private struct SearchTriggerButtonStyle: ButtonStyle {
    let searchNamespace: Namespace.ID
    let isHovered: Bool
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
      let glyphScale: CGFloat = configuration.isPressed ? 0.86 : (isHovered ? 1.08 : 1.0)
      let fillOpacity = configuration.isPressed ? 0.24 : (isHovered ? 0.20 : 0.12)
      let strokeOpacity = configuration.isPressed ? 0.32 : (isHovered ? 0.28 : 0.16)
      configuration.label
        .scaleEffect(reduceMotion ? 1.0 : glyphScale)
        .animation(
          reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.65),
          value: configuration.isPressed
        )
        .animation(
          reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.65),
          value: isHovered
        )
        .matchedGeometryEffect(
          id: "searchGlyph", in: searchNamespace, properties: .position
        )
        .frame(width: 30, height: 26)
        .background {
          Capsule()
            .fill(.white.opacity(fillOpacity))
            .strokeBorder(.white.opacity(strokeOpacity), lineWidth: 1)
            .matchedGeometryEffect(id: "searchPill", in: searchNamespace)
        }
        .contentShape(.capsule)
    }
  }

  /// Live Activities of the expanded notch, on both sides of the camera housing.
  private struct ActivityStrip: View {
    let hub: NotchHub
    let activities: [PublishedActivity]
    let obscuredWidth: CGFloat

    var body: some View {
      HStack(spacing: 0) {
        ActivityRow(hub: hub, activities: activities.prefix(1), alignment: .leading)
        Color.clear.frame(width: obscuredWidth)
        ActivityRow(hub: hub, activities: activities.dropFirst(), alignment: .trailing)
      }
    }
  }

  private struct ActivityRow: View {
    let hub: NotchHub
    let activities: ArraySlice<PublishedActivity>
    let alignment: UnitPoint

    var body: some View {
      FadingScrollRow {
        HStack(spacing: 12) {
          ForEach(activities) { item in
            HStack(spacing: 6) {
              LiveActivityLabel(item: item)
              LiveActivityButton(activity: item.activity) { hub.performAction(of: item) }
            }
          }
        }
        .fixedSize(horizontal: true, vertical: false)
        .frame(maxHeight: .infinity)
      }
      .defaultScrollAnchor(alignment)
      .frame(maxWidth: .infinity)
      .font(.caption.weight(.medium))
      .foregroundStyle(.secondary)
    }
  }

  /// Shown while files are dragged over the notch and more than one plugin takes them: a tile per
  /// plugin, and the files go to the one they are dropped on.
  private struct FileDropChooserView: View {
    let hub: NotchHub
    let choices: [FileDropChoice]

    var body: some View {
      VStack(spacing: 10) {
        Text(NotchStrings.string("Drop the files on one of these"))
          .font(.callout)
          .foregroundStyle(.secondary)
        HStack(spacing: 12) {
          ForEach(choices) { choice in
            FileDropTile(hub: hub, choice: choice)
          }
        }
        .frame(maxHeight: .infinity)
      }
      .task { await dismissWhenTheDragIsOver() }
    }

    /// The tiles are drop targets of their own, so the window's drop view no longer hears when the
    /// drag is cancelled or released elsewhere. The left button is up once a drag is over; the
    /// short wait lets a drop on a tile finish first. This runs only while the chooser is shown.
    private func dismissWhenTheDragIsOver() async {
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(200))
        guard NSEvent.pressedMouseButtons & 1 == 0 else { continue }
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled else { return }
        hub.fileDragEnded()
        return
      }
    }
  }

  private struct FileDropTile: View {
    let hub: NotchHub
    let choice: FileDropChoice
    @State private var isTargeted = false

    var body: some View {
      VStack(spacing: 8) {
        Image(systemName: choice.systemImage)
          .font(.system(size: 28))
        Text(choice.title)
          .font(.headline)
          .lineLimit(1)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(
        RoundedRectangle(cornerRadius: 16, style: .continuous)
          .fill(isTargeted ? Color.accentColor.opacity(0.35) : Color.white.opacity(0.08))
      )
      .overlay(
        RoundedRectangle(cornerRadius: 16, style: .continuous)
          .strokeBorder(
            isTargeted ? Color.accentColor : Color.white.opacity(0.2),
            style: StrokeStyle(lineWidth: isTargeted ? 2 : 1, dash: [6, 4]))
      )
      .accessibilityElement(children: .combine)
      .accessibilityLabel(NotchStrings.format("Drop files on %@", choice.title))
      .onDrop(
        of: [.fileURL],
        delegate: FileDropTileDelegate(hub: hub, id: choice.id, isTargeted: $isTargeted))
    }
  }

  private struct FileDropTileDelegate: DropDelegate {
    let hub: NotchHub
    let id: PluginID
    @Binding var isTargeted: Bool

    func validateDrop(info: DropInfo) -> Bool {
      info.hasItemsConforming(to: [.fileURL])
    }

    func dropEntered(info: DropInfo) {
      isTargeted = true
    }

    func dropExited(info: DropInfo) {
      isTargeted = false
    }

    /// Never `.move`: the source could then remove the user's file.
    func dropUpdated(info: DropInfo) -> DropProposal? {
      DropProposal(operation: .copy)
    }

    func performDrop(info: DropInfo) -> Bool {
      isTargeted = false
      let providers = info.itemProviders(for: [.fileURL])
      guard !providers.isEmpty else { return false }
      Task { @MainActor [hub, id] in
        var urls: [URL] = []
        for provider in providers {
          if let url = await Self.fileURL(of: provider) { urls.append(url) }
        }
        // Never hand over part of a drop: a plugin that takes any number would take the part.
        guard urls.count == providers.count else {
          hub.fileDragEnded()
          return
        }
        _ = hub.receiveDroppedFiles(urls, into: id)
      }
      return true
    }

    private static func fileURL(of provider: NSItemProvider) async -> URL? {
      await withCheckedContinuation { continuation in
        _ = provider.loadObject(ofClass: URL.self) { (url: URL?, _: (any Error)?) in
          continuation.resume(returning: Self.normalized(url))
        }
      }
    }

    /// A file URL, never a file reference such as `/.file/id=…`, which has no name extension.
    private nonisolated static func normalized(_ url: URL?) -> URL? {
      guard let url, url.isFileURL else { return nil }
      let object = url as NSURL
      return object.isFileReferenceURL() ? object.filePathURL : url
    }
  }
#endif
