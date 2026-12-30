#if os(macOS)
  import AppKit
  import SwiftUI

  /// Keeps the notch panel in sync with the core state and the connected displays.
  ///
  /// The panel is a transparent canvas whose frame depends only on the display. The visible notch is
  /// drawn and animated inside it, so opening and closing never moves a window or a tracking area
  /// from under the pointer. Everything outside the visible notch is click-through.
  ///
  /// Entirely event-driven: it does no work while nothing changes.
  @MainActor
  public final class NotchWindowController: NSObject {
    private static let movementEvents: NSEvent.EventTypeMask = [
      .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
      .leftMouseUp, .rightMouseUp, .otherMouseUp,
    ]

    private let hub: NotchRig
    private let panel = NotchPanel()
    /// Transparent and never click-through. Created while an active plugin accepts file drops
    /// (and the Command Palette is closed) or while click-only compact mode needs a click target
    /// with the global movement monitor detached. See `FileDropView`.
    private var dropPanel: NotchPanel?
    private let surface: NotchSurfaceView
    private var presentationObserver: PresentationObserver?
    private var visualizerVisibilityObserver: VisualizerVisibilityObserver?
    private var eventMonitors: [Any] = []
    private var globalMovementMonitor: Any?
    private var currentPresentation: NotchPresentation?
    private var currentHoverZones: HoverZones?
    private var currentHoverConfiguration: HoverStateMachine.Configuration = .default
    private var currentMode: NotchHostModel.Mode = .compact
    /// Tracks active menus and popovers weakly so duplicate or missed close events cannot drift.
    private let openMenusAndPopovers = NSHashTable<NSObject>.weakObjects()
    private var isTrackingPanelDrag = false
    private lazy var hover = HoverController(hub: hub) { [weak self] in
      HoverController.Pointer(
        location: NSEvent.mouseLocation,
        isInteracting: NSEvent.pressedMouseButtons != 0 || (self?.hasOpenMenuOrPopover ?? false))
    }

    public init(hub: NotchRig) {
      self.hub = hub
      surface = NotchSurfaceView(content: NotchHostingView(hub: hub))
      super.init()
      panel.contentView = surface
      panel.sharingType = hub.settings.values.isHiddenFromScreenCapture ? .none : .readOnly
      panel.onCancel = { [host = hub.host] in
        if host.mode == .commandPalette {
          host.collapse()
        }
      }
      surface.onSwipe = { [hub] direction in
        guard hub.host.mode == .expanded else { return }
        hub.selectPlugin(offsetBy: direction == .left ? 1 : -1)
      }
      configureFileDrop(surface)
    }

    isolated deinit {
      guard
        presentationObserver != nil
          || visualizerVisibilityObserver != nil
          || !eventMonitors.isEmpty
          || globalMovementMonitor != nil
          || dropPanel != nil
      else {
        return
      }
      presentationObserver = nil
      visualizerVisibilityObserver?.stop()
      visualizerVisibilityObserver = nil
      NotificationCenter.default.removeObserver(self)
      NSWorkspace.shared.notificationCenter.removeObserver(self)
      DistributedNotificationCenter.default().removeObserver(self)
      eventMonitors.forEach(NSEvent.removeMonitor)
      eventMonitors = []
      tearDownGlobalMovementMonitor()
      panel.orderOut(nil)
      tearDownDropPanel()
    }

    public func openCommandPalette() {
      environmentDidChange()
      guard hub.presentation != nil else { return }
      hub.host.openCommandPalette()
    }

    public func toggleCommandPalette() {
      if hub.host.mode == .commandPalette {
        hub.host.collapse()
      } else {
        openCommandPalette()
      }
    }

    public func show() {
      guard presentationObserver == nil else { return }
      hub.audioChannels.isReduceMotionEnabled =
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      observeEnvironment()
      environmentDidChange()
      presentationObserver = PresentationObserver(hub: hub) { [weak self] in
        self?.apply($0)
      }
      visualizerVisibilityObserver = VisualizerVisibilityObserver(hub: hub)
    }

    public func close() {
      presentationObserver = nil
      visualizerVisibilityObserver?.stop()
      visualizerVisibilityObserver = nil
      hub.audioChannels.updateVisibility([])
      NotificationCenter.default.removeObserver(self)
      NSWorkspace.shared.notificationCenter.removeObserver(self)
      DistributedNotificationCenter.default().removeObserver(self)
      eventMonitors.forEach(NSEvent.removeMonitor)
      eventMonitors = []
      tearDownGlobalMovementMonitor()
      openMenusAndPopovers.removeAllObjects()
      isTrackingPanelDrag = false
      hover.stop(configuration: currentHoverConfiguration)
      orderOut()
    }

    private func orderOut() {
      setIgnoresMouseEvents(true)
      panel.orderOut(nil)
      tearDownDropPanel()
    }

    private func configureFileDrop(_ view: FileDropView) {
      view.onPointerActivity = { [weak self] in self?.pointerDidChange() }
      view.onFileDragEntered = { [weak self] files in
        guard let self, self.hub.fileDragEntered(files) else { return false }
        if let presentation = self.hub.presentation {
          self.surface.interactiveFrame = self.panel.convertFromScreen(presentation.frame)
        }
        self.updateClickThrough()
        return true
      }
      view.onFilesDropped = { [hub] in hub.receiveDroppedFiles($0) }
      view.onFileDragEnded = { [hub] in hub.fileDragEnded() }
    }

    private func makeDropPanel() -> NotchPanel {
      let dropPanel = NotchPanel()
      let dropView = FileDropView()
      configureFileDrop(dropView)
      dropView.onClick = { [weak self] in
        guard let self else { return }
        if self.hub.host.mode == .compact {
          self.hub.host.expand()
        }
        self.pointerDidChange()
      }
      dropPanel.ignoresMouseEvents = false
      dropPanel.sharingType = panel.sharingType
      dropPanel.contentView = dropView
      self.dropPanel = dropPanel
      return dropPanel
    }

    private func updateDropPanel(for presentation: NotchPresentation, panelWasReordered: Bool) {
      let dropFrame =
        presentation.fileDropFrame
        ?? (currentMode == .compact && !currentHoverConfiguration.opensOnHover
          ? presentation.frame : nil)
      guard let dropFrame else {
        tearDownDropPanel()
        return
      }
      let created = self.dropPanel == nil
      let dropPanel = self.dropPanel ?? makeDropPanel()
      dropPanel.sharingType = panel.sharingType
      let frameChanged = dropPanel.frame != dropFrame
      if frameChanged {
        dropPanel.setFrame(dropFrame, display: true)
      }
      if created || frameChanged || panelWasReordered {
        orderDropPanelBelowPanel()
      }
    }

    private func orderDropPanelBelowPanel() {
      guard let dropPanel, panel.isVisible, panel.windowNumber > 0 else { return }
      dropPanel.order(.below, relativeTo: panel.windowNumber)
    }

    private func tearDownDropPanel() {
      guard let dropPanel else { return }
      self.dropPanel = nil
      dropPanel.ignoresMouseEvents = true
      dropPanel.orderOut(nil)
      dropPanel.contentView = nil
      dropPanel.close()
    }

    // MARK: Environment

    private func observeEnvironment() {
      let center = NotificationCenter.default
      center.addObserver(
        self, selector: #selector(workspaceOrScreenDidChange),
        name: NSApplication.didChangeScreenParametersNotification, object: nil)
      center.addObserver(
        self, selector: #selector(panelDidResignKey),
        name: NSWindow.didResignKeyNotification, object: panel)
      for name in [NSMenu.didBeginTrackingNotification, NSPopover.didShowNotification] {
        center.addObserver(
          self, selector: #selector(menuOrPopoverDidOpen(_:)), name: name, object: nil)
      }
      for name in [NSMenu.didEndTrackingNotification, NSPopover.didCloseNotification] {
        center.addObserver(
          self, selector: #selector(menuOrPopoverDidClose(_:)), name: name, object: nil)
      }

      let workspaceCenter = NSWorkspace.shared.notificationCenter
      workspaceCenter.addObserver(
        self, selector: #selector(applicationDidActivate),
        name: NSWorkspace.didActivateApplicationNotification, object: nil)
      workspaceCenter.addObserver(
        self, selector: #selector(workspaceOrScreenDidChange),
        name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
      workspaceCenter.addObserver(
        self, selector: #selector(systemDidWake),
        name: NSWorkspace.didWakeNotification, object: nil)
      workspaceCenter.addObserver(
        self, selector: #selector(systemWillSleep),
        name: NSWorkspace.willSleepNotification, object: nil)
      workspaceCenter.addObserver(
        self, selector: #selector(screensDidSleep),
        name: NSWorkspace.screensDidSleepNotification, object: nil)
      workspaceCenter.addObserver(
        self, selector: #selector(screensDidWake),
        name: NSWorkspace.screensDidWakeNotification, object: nil)
      workspaceCenter.addObserver(
        self, selector: #selector(accessibilityDisplayOptionsDidChange),
        name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)

      let distributedCenter = DistributedNotificationCenter.default()
      distributedCenter.addObserver(
        self, selector: #selector(screenIsLocked),
        name: Notification.Name("com.apple.screenIsLocked"), object: nil)
      distributedCenter.addObserver(
        self, selector: #selector(screenIsUnlocked),
        name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)

      // A click is the cheapest signal that the user moved to another display. Unlike keyboard
      // monitors, global mouse monitors need no Accessibility permission.
      let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
      if let monitor = NSEvent.addGlobalMonitorForEvents(
        matching: clicks, handler: { [weak self] _ in self?.handleExternalClick() })
      {
        eventMonitors.append(monitor)
      }

      // The local monitor covers the time when the pointer is over this app's own windows. The
      // global movement monitor is managed dynamically in `syncGlobalMovementMonitor()` so it stays
      // detached in click-only compact mode.
      let localMonitor = NSEvent.addLocalMonitorForEvents(
        matching: Self.movementEvents.union(clicks)
      ) { [weak self] event in
        self?.handleLocalMouseEvent(event)
        return event
      }
      if let localMonitor {
        eventMonitors.append(localMonitor)
      }
    }

    private func syncGlobalMovementMonitor() {
      let shouldMonitor = GlobalMovementMonitorPolicy.shouldMonitor(
        hasPresentation: currentPresentation != nil,
        opensOnHover: currentHoverConfiguration.opensOnHover,
        mode: currentMode
      )
      if shouldMonitor {
        guard globalMovementMonitor == nil else { return }
        globalMovementMonitor = NSEvent.addGlobalMonitorForEvents(
          matching: Self.movementEvents,
          handler: { [weak self] _ in self?.pointerDidChange() }
        )
      } else {
        tearDownGlobalMovementMonitor()
      }
    }

    private func tearDownGlobalMovementMonitor() {
      guard let monitor = globalMovementMonitor else { return }
      globalMovementMonitor = nil
      NSEvent.removeMonitor(monitor)
    }

    private var hasOpenMenuOrPopover: Bool {
      openMenusAndPopovers.allObjects.contains { object in
        if let popover = object as? NSPopover {
          return popover.isShown
        }
        return true
      }
    }

    @objc private func menuOrPopoverDidOpen(_ notification: Notification) {
      if let object = notification.object as? NSObject {
        openMenusAndPopovers.add(object)
        pointerDidChange()
      }
    }

    @objc private func menuOrPopoverDidClose(_ notification: Notification) {
      if let object = notification.object as? NSObject {
        openMenusAndPopovers.remove(object)
      }
      pointerDidChange()
    }

    private func handleLocalMouseEvent(_ event: NSEvent) {
      switch event.type {
      case .leftMouseDown, .rightMouseDown, .otherMouseDown:
        if event.window === panel {
          isTrackingPanelDrag = true
        }
      case .leftMouseUp, .rightMouseUp, .otherMouseUp:
        if NSEvent.pressedMouseButtons == 0 {
          isTrackingPanelDrag = false
        }
      default:
        break
      }
      pointerDidChange()
    }

    private func pointerDidChange() {
      hover.refresh(
        zones: currentHoverZones,
        configuration: currentHoverConfiguration,
        mode: currentMode
      )
      updateClickThrough()
    }

    private func updateClickThrough() {
      let pressedButtons = NSEvent.pressedMouseButtons
      if pressedButtons == 0 {
        isTrackingPanelDrag = false
      }
      // A drag that started in the notch may leave it, and must keep its window until it ends.
      if isTrackingPanelDrag {
        setIgnoresMouseEvents(false)
        return
      }
      let presentation = currentPresentation
      let isOverNotch =
        presentation?.frame.containsBoundaryPointer(NSEvent.mouseLocation) ?? false
      // External drags only need the panel when a plugin can accept dropped files.
      let acceptsPointer =
        isOverNotch && (pressedButtons == 0 || presentation?.fileDropFrame != nil)
      setIgnoresMouseEvents(!acceptsPointer)
    }

    private func setIgnoresMouseEvents(_ ignores: Bool) {
      if panel.ignoresMouseEvents != ignores {
        panel.ignoresMouseEvents = ignores
      }
    }

    private func handleExternalClick() {
      if hub.host.mode != .compact {
        hub.host.collapse()
      }
      environmentDidChange()
      pointerDidChange()
    }

    @objc private func applicationDidActivate() {
      environmentDidChange()
      pointerDidChange()
    }

    @objc private func workspaceOrScreenDidChange() {
      environmentDidChange()
      pointerDidChange()
      orderDropPanelBelowPanel()
    }

    @objc private func systemWillSleep() {
      isTrackingPanelDrag = false
      openMenusAndPopovers.removeAllObjects()
      hover.stop()
      setIgnoresMouseEvents(true)
      hub.audioChannels.isDisplaySleeping = true
      hub.syncAudioVisualizerVisibility()
    }

    @objc private func systemDidWake() {
      hub.audioChannels.isDisplaySleeping = false
      workspaceOrScreenDidChange()
      hub.syncAudioVisualizerVisibility()
    }

    @objc private func screensDidSleep() {
      hub.audioChannels.isDisplaySleeping = true
      hub.syncAudioVisualizerVisibility()
    }

    @objc private func screensDidWake() {
      hub.audioChannels.isDisplaySleeping = false
      hub.syncAudioVisualizerVisibility()
    }

    @objc private func screenIsLocked() {
      hub.audioChannels.isScreenLocked = true
      hub.syncAudioVisualizerVisibility()
    }

    @objc private func screenIsUnlocked() {
      hub.audioChannels.isScreenLocked = false
      hub.syncAudioVisualizerVisibility()
    }

    @objc private func accessibilityDisplayOptionsDidChange() {
      hub.audioChannels.isReduceMotionEnabled =
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      hub.syncAudioVisualizerVisibility()
    }

    private func environmentDidChange() {
      hub.host.displays = NSScreen.screens.compactMap(\.displayMetrics)
      hub.host.pointer = NSEvent.mouseLocation
      hub.activities.inferredContext = SmartContextResolver.context(
        forBundleIdentifier: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    }

    @objc private func panelDidResignKey() {
      if hub.host.mode == .commandPalette {
        hub.host.collapse()
      }
    }

    // MARK: Presentation

    private func apply(_ state: NotchWindowState) {
      currentPresentation = state.presentation
      currentHoverZones = state.hoverZones
      currentHoverConfiguration = state.hoverConfiguration
      currentMode = state.mode
      syncGlobalMovementMonitor()
      guard let presentation = state.presentation else {
        panel.acceptsKeyboard = false
        isTrackingPanelDrag = false
        if state.mode != .compact {
          hub.host.collapse()
        }
        orderOut()
        hover.stop(configuration: state.hoverConfiguration)
        return
      }
      // Ordering the panel out returns the keyboard to the app the user came from.
      if !presentation.acceptsKeyboard, panel.isKeyWindow {
        panel.acceptsKeyboard = false
        panel.orderOut(nil)
      }
      panel.sharingType = presentation.isHiddenFromScreenCapture ? .none : .readOnly
      // Safe to compare: the panel is never animated, so its frame is always the last one set.
      if panel.frame != presentation.canvas {
        panel.setFrame(presentation.canvas, display: true)
      }
      surface.interactiveFrame = panel.convertFromScreen(presentation.frame)
      let panelWasReordered = updateKeyboardFocus(presentation.acceptsKeyboard)
      updateDropPanel(for: presentation, panelWasReordered: panelWasReordered)
      pointerDidChange()
    }

    private func updateKeyboardFocus(_ acceptsKeyboard: Bool) -> Bool {
      panel.acceptsKeyboard = acceptsKeyboard
      if acceptsKeyboard {
        panel.makeKeyAndOrderFront(nil)
        return true
      } else if !panel.isVisible {
        panel.orderFrontRegardless()
        return true
      }
      return false
    }
  }

  /// Keeps registered audio level channels synchronized with the compact notch visibility rules.
  @MainActor
  private final class VisualizerVisibilityObserver {
    private let hub: NotchRig
    private var isStopped = false

    init(hub: NotchRig) {
      self.hub = hub
      update()
    }

    func stop() {
      isStopped = true
    }

    private func update() {
      guard !isStopped else { return }
      let visible = track()
      hub.audioChannels.updateVisibility(visible)
    }

    private func track() -> Set<ContributionID> {
      withObservationTracking {
        _ = hub.audioChannels.revision
        return hub.visibleCompactAudioVisualizerChannels
      } onChange: { [weak self] in
        Task { @MainActor in self?.update() }
      }
    }
  }
#endif
