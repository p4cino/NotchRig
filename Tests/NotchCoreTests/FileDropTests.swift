import Foundation
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import NotchCore

#if os(macOS)
  import AppKit
#endif

@MainActor
struct FileDropTests {
  private let hub = NotchRig(store: InMemoryStore())
  private let receiver = DropLog()
  private let files = [URL(filePath: "/tmp/a.txt"), URL(filePath: "/tmp/b.txt")]

  private func registerPlugins() throws {
    try hub.plugins.register(ProbePlugin.self) { ProbePlugin(probe: Probe()) }
    try hub.plugins.register(DropPlugin.self) { [receiver] in DropPlugin(log: receiver) }
  }

  @Test func dragExpandsNotchOnReceivingPlugin() throws {
    try registerPlugins()
    #expect(hub.expandedPlugin == ProbePlugin.manifest.id)

    #expect(hub.fileDragEntered())
    #expect(hub.host.mode == .expanded)
    #expect(hub.expandedPlugin == DropPlugin.manifest.id)

    #expect(hub.receiveDroppedFiles(files))
    #expect(receiver.drops == [files])
    #expect(hub.host.mode == .expanded)
  }

  @Test func dragWithoutReceiverLeavesNotchAlone() throws {
    try hub.plugins.register(ProbePlugin.self) { ProbePlugin(probe: Probe()) }

    #expect(!hub.fileDragEntered())
    #expect(hub.host.mode == .compact)
    #expect(!hub.receiveDroppedFiles(files))
  }

  @Test func disabledReceiverGetsNothing() throws {
    try registerPlugins()
    #expect(hub.fileDragEntered())
    hub.plugins.setEnabled(false, for: DropPlugin.manifest.id)

    #expect(!hub.receiveDroppedFiles(files))
    #expect(!hub.fileDragEntered())
    #expect(receiver.drops.isEmpty)
  }

  @Test func focusFilterHidesAndRestoresFileDropTarget() async throws {
    hub.host.displays = [.macBook]
    hub.host.pointer = CGPoint(x: 700, y: 500)
    try registerPlugins()
    let dropID = DropPlugin.manifest.id
    // ProbePlugin publishes a Live Activity when registered, so the compact notch has wings.
    let compactActive = try #require(hub.geometry).compactFrame(hasActivities: true)
    var observedDropFrames: [CGRect?] = []
    let observer = PresentationObserver(hub: hub) { presentation in
      observedDropFrames.append(presentation?.fileDropFrame)
    }
    #expect(hub.fileDropTarget == dropID)
    #expect(observedDropFrames == [compactActive])

    hub.focusPolicy = FocusFilterPolicy(hiddenPlugins: [dropID])
    await settle()
    #expect(hub.fileDropTarget == nil)
    #expect(!hub.fileDragEntered())
    #expect(!hub.receiveDroppedFiles(files))
    #expect(receiver.drops.isEmpty)
    #expect(observedDropFrames == [compactActive, nil])

    hub.focusPolicy = .unrestricted
    await settle()
    #expect(hub.fileDropTarget == dropID)
    #expect(observedDropFrames == [compactActive, nil, compactActive])
    withExtendedLifetime(observer) {}
  }

  @Test func openReceiverKeepsTheDropForItself() throws {
    try registerPlugins()
    try hub.plugins.register(OtherDropPlugin.self) { [receiver] in OtherDropPlugin(log: receiver) }
    #expect(hub.fileDropTarget == DropPlugin.manifest.id)

    hub.host.expand()
    hub.host.selectedPlugin = OtherDropPlugin.manifest.id
    #expect(hub.fileDropTarget == OtherDropPlugin.manifest.id)
  }

  @Test func commandPaletteIgnoresDragsAndEmptyDropsAreRefused() throws {
    try registerPlugins()
    #expect(!hub.receiveDroppedFiles([]))

    hub.host.openCommandPalette()
    #expect(!hub.fileDragEntered())
    #expect(!hub.receiveDroppedFiles(files))
    #expect(hub.host.mode == .commandPalette)
    #expect(receiver.drops.isEmpty)
  }

  @Test func dropFrameExistsOnlyWhileAReceiverIsActiveAndPaletteIsClosed() async throws {
    hub.host.displays = [.macBook]
    hub.host.pointer = CGPoint(x: 700, y: 500)
    #expect(hub.presentation?.fileDropFrame == nil)

    try hub.plugins.register(DropPlugin.self) { [receiver] in DropPlugin(log: receiver) }
    let geometry = try #require(hub.geometry)
    let compactIdle = geometry.compactFrame(hasActivities: false)
    #expect(hub.presentation?.fileDropFrame == compactIdle)

    // Expanding keeps the same drop frame so a quick drop that expands mid-drag still lands.
    hub.host.expand()
    #expect(hub.presentation?.fileDropFrame == compactIdle)

    // Live Activities widen the compact notch and its drop frame together.
    hub.activities.publish(.stub("timer"), from: DropPlugin.manifest.id)
    let compactActive = geometry.compactFrame(hasActivities: true)
    #expect(hub.presentation?.fileDropFrame == compactActive)

    // The Command Palette refuses file drops, so the drop window disappears while it is open.
    hub.host.openCommandPalette()
    #expect(hub.presentation?.fileDropFrame == nil)
    hub.host.collapse()
    #expect(hub.presentation?.fileDropFrame == compactActive)

    // Disabling the receiver immediately notifies observers to tear down the drop window, and
    // switching tabs does not trigger spurious presentation updates.
    try hub.plugins.register(ProbePlugin.self) { ProbePlugin(probe: Probe()) }
    var observedDropFrames: [CGRect?] = []
    let observer = PresentationObserver(hub: hub) { presentation in
      observedDropFrames.append(presentation?.fileDropFrame)
    }
    hub.host.selectedPlugin = DropPlugin.manifest.id
    await settle()
    #expect(observedDropFrames == [compactActive])

    hub.plugins.setEnabled(false, for: DropPlugin.manifest.id)
    await settle()
    #expect(observedDropFrames == [compactActive, nil])

    hub.plugins.setEnabled(true, for: DropPlugin.manifest.id)
    await settle()
    #expect(observedDropFrames == [compactActive, nil, compactActive])
    withExtendedLifetime(observer) {}
  }

  @Test func dropFrameStaysInsideVisibleNotchAndOmitsEmptyDisplays() throws {
    try registerPlugins()
    let narrow = DisplayMetrics(
      id: 5,
      frame: CGRect(x: 0, y: 0, width: 400, height: 300),
      safeAreaTop: 32,
      auxiliaryLeftWidth: 107,
      auxiliaryRightWidth: 108,
      menuBarHeight: 33,
      isBuiltIn: true
    )
    hub.host.displays = [narrow]
    hub.activities.publish(.stub("timer"), from: ProbePlugin.manifest.id)
    hub.host.expand()

    let expanded = try #require(hub.presentation)
    let dropFrame = try #require(expanded.fileDropFrame)
    #expect(expanded.frame.contains(dropFrame))
    #expect(dropFrame.width == expanded.frame.width)

    let tiny = DisplayMetrics(id: 6, frame: CGRect(x: 0, y: 0, width: 10, height: 2))
    hub.host.displays = [tiny]
    #expect(hub.presentation?.fileDropFrame == nil)
  }

  #if os(macOS)
    @Test func fileDropViewChecksBoundsAndForwardsOptionalClicks() throws {
      let view = FileDropView()
      view.frame = CGRect(x: 0, y: 0, width: 100, height: 32)

      #expect(view.registeredDraggedTypes.contains(.fileURL))
      #expect(view.accepts(CGPoint(x: 0, y: 0)))
      #expect(view.accepts(CGPoint(x: 100, y: 32)))
      #expect(!view.accepts(CGPoint(x: 101, y: 16)))
      #expect(!view.accepts(CGPoint(x: 50, y: -1)))

      #expect(!view.acceptsFirstMouse(for: nil))
      var clickCount = 0
      view.onClick = { clickCount += 1 }
      #expect(view.acceptsFirstMouse(for: nil))

      let event = try #require(
        NSEvent.mouseEvent(
          with: .leftMouseDown,
          location: CGPoint(x: 50, y: 16),
          modifierFlags: [],
          timestamp: 0,
          windowNumber: 0,
          context: nil,
          eventNumber: 0,
          clickCount: 1,
          pressure: 1
        )
      )
      view.mouseDown(with: event)
      #expect(clickCount == 1)
    }
  #endif
}

@MainActor
private final class DropLog {
  var drops: [[URL]] = []
}

private class DropPlugin: FileDropReceiver {
  class var manifest: PluginManifest {
    PluginManifest(
      id: PluginID("test.drop"), name: "Drop", summary: "Accepts files.", category: .system,
      systemImage: "ant")
  }

  private let log: DropLog

  required init(log: DropLog) {
    self.log = log
  }

  func start(context: PluginContext) {}
  func stop() {}

  func receiveDroppedFiles(_ urls: [URL]) {
    log.drops.append(urls)
  }
}

private final class OtherDropPlugin: DropPlugin {
  override class var manifest: PluginManifest {
    PluginManifest(
      id: PluginID("test.drop.other"), name: "Other", summary: "Accepts files.", category: .system,
      systemImage: "ant")
  }
}
