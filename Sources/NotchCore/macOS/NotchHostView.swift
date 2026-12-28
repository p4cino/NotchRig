#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  extension Animation {
    /// Opens, closes and rearranges the notch.
    static let notch = Animation.spring(response: 0.28, dampingFraction: 0.82)
  }

  /// Root of the notch window's content. Draws the notch at its place on the window's canvas.
  struct NotchHostView: View {
    let hub: NotchHub

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
      if let geometry = hub.geometry, let presentation = hub.presentation {
        let (frame, canvas) = (presentation.frame, presentation.canvas)
        content(geometry)
          .frame(width: frame.width, height: frame.height, alignment: .top)
          .clipShape(contentShape(presentation))
          .background { NotchBackground(presentation: presentation) }
          .padding(.leading, frame.minX - canvas.minX)
          .padding(.top, canvas.maxY - frame.maxY)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
          .animation(reduceMotion ? nil : .notch, value: presentation)
          .id(geometry.display.id)
      }
    }

    /// Every mode is laid out at its final size and only revealed by the growing outline, so nothing
    /// reflows while the notch is animated.
    private func content(_ geometry: NotchGeometry) -> some View {
      let activities = hub.visibleActivities
      let expandedSize = geometry.expandedFrame(hasActivities: !activities.isEmpty).size
      return ZStack(alignment: .top) {
        switch hub.host.mode {
        case .compact:
          CompactNotchView(
            activities: activities,
            obscuredWidth: geometry.obscuredWidth,
            performAction: { hub.performAction(of: $0) }
          )
          .frame(size: geometry.compactFrame(hasActivities: !activities.isEmpty).size)
          .contentShape(.rect)
          .onTapGesture { hub.host.expand() }
          .transition(.opacity)
        case .expanded:
          ExpandedNotchView(hub: hub, geometry: geometry)
            .frame(size: expandedSize)
            .transition(.expandedNotch)
        case .commandPalette:
          CommandPaletteView(hub: hub)
            .padding(.top, geometry.obscuredHeight)
            .frame(size: expandedSize)
            .transition(.expandedNotch)
        }
      }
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

  extension AnyTransition {
    fileprivate static var expandedNotch: AnyTransition {
      .opacity.combined(with: .scale(scale: 0.94, anchor: .top))
    }
  }

  /// Shows the leading activity left of the camera housing and the others right of it.
  private struct CompactNotchView: View {
    let activities: [PublishedActivity]
    let obscuredWidth: CGFloat
    let performAction: (PublishedActivity) -> Void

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

    /// An action replaces the icon, because a wing beside the camera housing cannot fit both.
    private func content(of item: PublishedActivity) -> some View {
      HStack(spacing: 6) {
        LiveActivityLabel(activity: item.activity, showsIcon: item.activity.action == nil)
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
    let activity: LiveActivity
    var showsIcon = true

    var body: some View {
      HStack(spacing: 4) {
        if showsIcon {
          Image(systemName: activity.systemImage)
            .accessibilityLabel(activity.title)
        }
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
    let geometry: NotchGeometry

    var body: some View {
      let activities = hub.rankedActivities
      VStack(spacing: 10) {
        if geometry.style == .notch {
          ActivityStrip(hub: hub, activities: activities, obscuredWidth: geometry.obscuredWidth)
            .frame(height: geometry.obscuredHeight)
        }
        HStack(spacing: 8) {
          PluginTabBar(entries: visibleEntries, selection: hub.expandedPlugin) {
            hub.host.selectedPlugin = $0
          }
          Button(NotchStrings.string("Command Palette"), systemImage: "magnifyingglass") {
            hub.host.openCommandPalette()
          }
          .labelStyle(.iconOnly)
          .help(NotchStrings.string("Command Palette"))
        }
        selectedContent
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Below the content rather than above it: a new activity must not move anything.
        if geometry.style == .pill, !activities.isEmpty {
          ActivityStrip(hub: hub, activities: activities, obscuredWidth: 0)
            .frame(height: 18)
        }
      }
      .buttonStyle(.notch)
      .padding(.top, geometry.style == .notch ? 0 : 12)
      .padding([.horizontal, .bottom], 16)
    }

    private var visibleEntries: [PluginRegistry.Entry] {
      hub.visiblePluginEntries
    }

    @ViewBuilder private var selectedContent: some View {
      if !hub.host.fileDropChoices.isEmpty {
        FileDropChooserView(hub: hub, choices: hub.host.fileDropChoices)
      } else if let entry = visibleEntries.first(where: { $0.id == hub.expandedPlugin }) {
        if let view = hub.plugins.activePlugin(entry.id)?.makeExpandedView() {
          view.id(entry.id)
        } else if let card = hub.externalPlugins.expandedCard(for: entry.id) {
          VStack(alignment: .leading, spacing: 6) {
            Text(card.title)
              .font(.headline)
              .lineLimit(1)
            if !card.body.isEmpty {
              ScrollView(.vertical) {
                Text(card.body)
                  .font(.callout)
                  .foregroundStyle(.secondary)
                  .frame(maxWidth: .infinity, alignment: .leading)
              }
            }
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
          .notchCard()
          .id(entry.id)
        } else {
          Text(entry.manifest.summary)
            .foregroundStyle(.secondary)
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
              LiveActivityLabel(activity: item.activity)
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
