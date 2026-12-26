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
      let activities = hub.activities.visible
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
      let activities = hub.activities.ranked
      VStack(spacing: 10) {
        if geometry.style == .notch {
          ActivityStrip(hub: hub, activities: activities, obscuredWidth: geometry.obscuredWidth)
            .frame(height: geometry.obscuredHeight)
        }
        HStack(spacing: 8) {
          PluginTabBar(entries: visibleEntries, selection: hub.expandedPlugin) {
            hub.host.selectedPlugin = $0
          }
          Button("Command Palette", systemImage: "magnifyingglass") {
            hub.host.openCommandPalette()
          }
          .labelStyle(.iconOnly)
          .help("Command Palette")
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
      if let entry = visibleEntries.first(where: { $0.id == hub.expandedPlugin }) {
        if let view = hub.plugins.activePlugin(entry.id)?.makeExpandedView() {
          view.id(entry.id)
        } else {
          Text(entry.manifest.summary)
            .foregroundStyle(.secondary)
        }
      } else if hub.plugins.entries.contains(where: { $0.state == .active }) {
        ContentUnavailableView(
          "Hidden by Focus",
          systemImage: "moon.fill",
          description: Text("Your active Focus filter hides all enabled plugins.")
        )
      } else {
        ContentUnavailableView(
          "No Active Plugins",
          systemImage: "puzzlepiece.extension",
          description: Text("Turn plugins on in Settings › Plugins.")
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
#endif
