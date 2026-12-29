#if os(macOS)
  import AppKit
  import Observation
  import PluginMediaCore
  import SwiftUI

  /// Manages the lifecycle, placement, and visibility of the floating YouTube Music mini-player.
  @MainActor
  final class MiniPlayerController: NSObject, MiniPlayerControlling {
    private struct ObservedState: Equatable {
      let isEnabled: Bool
      let edge: MiniPlayerEdge
      let hasSnapshot: Bool
      let appearance: MiniPlayerHostAppearance
    }

    private let media: MediaCoordinator
    private let sourceID: MediaSource.ID
    private let settings: YouTubeMusicSettings
    private let hostAppearance: @MainActor () -> MiniPlayerHostAppearance

    private var panel: MiniPlayerPanel?
    private var hostingView: MiniPlayerHostingView?
    private var isStarted = false
    private var generation: UInt64 = 0
    private var latest: ObservedState?

    init(
      media: MediaCoordinator,
      sourceID: MediaSource.ID,
      settings: YouTubeMusicSettings,
      hostAppearance: @escaping @MainActor () -> MiniPlayerHostAppearance
    ) {
      self.media = media
      self.sourceID = sourceID
      self.settings = settings
      self.hostAppearance = hostAppearance
      super.init()
    }

    isolated deinit {
      close()
    }

    func start() {
      guard !isStarted else { return }
      isStarted = true
      generation &+= 1
      NotificationCenter.default.addObserver(
        self,
        selector: #selector(screenDidChange),
        name: NSApplication.didChangeScreenParametersNotification,
        object: nil
      )
      let initial = track(generation: generation)
      latest = initial
      apply(initial)
    }

    func close() {
      isStarted = false
      generation &+= 1
      latest = nil
      NotificationCenter.default.removeObserver(self)
      tearDownPanel()
    }

    private func track(generation expectedGeneration: UInt64) -> ObservedState {
      withObservationTracking {
        currentState()
      } onChange: { [weak self] in
        // Called just before the change takes effect, so read the new value in a later turn.
        Task { @MainActor [weak self] in
          self?.update(expectedGeneration: expectedGeneration)
        }
      }
    }

    private func update(expectedGeneration: UInt64) {
      guard isStarted, generation == expectedGeneration else { return }
      let next = track(generation: expectedGeneration)
      guard next != latest else { return }
      latest = next
      apply(next)
    }

    private func currentState() -> ObservedState {
      ObservedState(
        isEnabled: settings.values.isMiniPlayerEnabled,
        edge: settings.values.miniPlayerEdge,
        hasSnapshot: media.session(sourceID)?.snapshot != nil,
        appearance: hostAppearance()
      )
    }

    private func apply(_ state: ObservedState) {
      guard isStarted, state.isEnabled, state.hasSnapshot else {
        tearDownPanel()
        return
      }

      let panel: MiniPlayerPanel
      if let existingPanel = self.panel, let existingHosting = self.hostingView {
        panel = existingPanel
        if existingHosting.rootView.surface != state.appearance.surface
          || existingHosting.rootView.glass != state.appearance.glass
        {
          existingHosting.rootView = MiniPlayerView(
            media: media,
            sourceID: sourceID,
            surface: state.appearance.surface,
            glass: state.appearance.glass
          )
        }
      } else {
        let createdPanel = MiniPlayerPanel()
        let createdHosting = MiniPlayerHostingView(
          rootView: MiniPlayerView(
            media: media,
            sourceID: sourceID,
            surface: state.appearance.surface,
            glass: state.appearance.glass
          )
        )
        createdPanel.contentView = createdHosting
        self.panel = createdPanel
        self.hostingView = createdHosting
        panel = createdPanel
      }

      panel.sharingType = state.appearance.isHiddenFromScreenCapture ? .none : .readOnly
      updateFrame(for: state.edge, on: panel)
      panel.orderFrontRegardless()
    }

    private func tearDownPanel() {
      guard let panel else { return }
      self.panel = nil
      hostingView = nil
      panel.orderOut(nil)
      panel.contentView = nil
      panel.close()
    }

    private func updateFrame(for edge: MiniPlayerEdge, on panel: MiniPlayerPanel) {
      guard let screen = targetScreen() else { return }
      let miniScreen = MiniPlayerScreen(
        frame: MiniPlayerRect(screen.frame),
        visibleFrame: MiniPlayerRect(screen.visibleFrame)
      )
      let frame = MiniPlayerGeometry.frame(for: edge, on: miniScreen).cgRect
      if panel.frame != frame {
        panel.setFrame(frame, display: true)
      }
    }

    private func targetScreen() -> NSScreen? {
      let pointer = NSEvent.mouseLocation
      return NSScreen.screens.first { $0.frame.contains(pointer) }
        ?? NSScreen.main
        ?? NSScreen.screens.first
    }

    @objc private func screenDidChange() {
      guard isStarted, let panel, let latest, latest.isEnabled, latest.hasSnapshot else { return }
      updateFrame(for: latest.edge, on: panel)
    }
  }

  /// Accepts the first click immediately because `MiniPlayerPanel` is non-activating.
  private final class MiniPlayerHostingView: NSHostingView<MiniPlayerView> {
    required init(rootView: MiniPlayerView) {
      super.init(rootView: rootView)
      sizingOptions = []
      safeAreaRegions = []
    }

    required init?(coder: NSCoder) {
      fatalError("MiniPlayerHostingView is created in code only")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  }
#endif
