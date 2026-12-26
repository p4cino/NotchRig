import Foundation
import NotchCore
import NotchPluginSDK
import Synchronization
import Testing

@testable import PluginWindowSnapping

@MainActor
final class WindowSnappingFakeHost: PluginHost {
  var commands: [PluginCommand] = []

  func publish(_ activity: LiveActivity, from plugin: PluginID) {}
  func endActivity(key: String, from plugin: PluginID) {}
  func setCommands(_ commands: [PluginCommand], from plugin: PluginID) {
    self.commands = commands
  }
}

final class WindowSnappingFakePermissions: WindowSnapPermissionClient, Sendable {
  private struct State: Sendable {
    var trusted: Bool
    var promptResult: Bool
    var trustedChecks = 0
    var promptCount = 0
  }

  private let state: Mutex<State>

  init(trusted: Bool = true, promptResult: Bool = true) {
    self.state = Mutex(State(trusted: trusted, promptResult: promptResult))
  }

  var trustedChecks: Int { state.withLock { $0.trustedChecks } }
  var promptCount: Int { state.withLock { $0.promptCount } }

  func isTrusted() -> Bool {
    state.withLock {
      $0.trustedChecks += 1
      return $0.trusted
    }
  }

  func requestAccess() -> Bool {
    state.withLock {
      $0.promptCount += 1
      return $0.promptResult
    }
  }
}

final class WindowSnappingFakeSnapper: WindowSnapper, Sendable {
  private struct State: Sendable {
    var displays: [SnapDisplay]
    var currentFrame: Result<SnapRect, WindowSnapError>
    var writtenFrames: [SnapRect] = []
    var writeResult: Result<Void, WindowSnapError> = .success(())
  }

  private let state: Mutex<State>

  init(displays: [SnapDisplay], currentFrame: Result<SnapRect, WindowSnapError>) {
    self.state = Mutex(State(displays: displays, currentFrame: currentFrame))
  }

  var writtenFrames: [SnapRect] { state.withLock { $0.writtenFrames } }

  func displays() -> [SnapDisplay] { state.withLock { $0.displays } }
  func focusedWindowFrame() -> Result<SnapRect, WindowSnapError> {
    state.withLock { $0.currentFrame }
  }
  func setFocusedWindowFrame(_ frame: SnapRect) -> Result<Void, WindowSnapError> {
    state.withLock {
      $0.writtenFrames.append(frame)
      return $0.writeResult
    }
  }
}

@MainActor
final class WindowSnappingFakeWatcher: DragToTopWatcher {
  private(set) var startCount = 0
  private(set) var stopCount = 0
  private(set) var isRunning = false
  private var onDrag: (@MainActor @Sendable (SnapZone) -> Void)?

  func start(onTopEdgeDrag: @escaping @MainActor @Sendable (SnapZone) -> Void) {
    startCount += 1
    isRunning = true
    onDrag = onTopEdgeDrag
  }

  func stop() {
    stopCount += 1
    isRunning = false
    onDrag = nil
  }

  func emit(_ zone: SnapZone) {
    onDrag?(zone)
  }
}

@Suite("PluginWindowSnapping")
struct WindowSnappingTests {
  // Primary display: 1512x982 with 24pt menu bar and 50pt Dock.
  private static let primary = SnapDisplay(
    id: "primary",
    frame: SnapRect(x: 0, y: 0, width: 1512, height: 982),
    visibleFrame: SnapRect(x: 0, y: 50, width: 1512, height: 908),
    isPrimary: true
  )

  // Secondary display to the right, taller (2560x1440), bottom-aligned below primary (y = -200).
  private static let secondaryRight = SnapDisplay(
    id: "right",
    frame: SnapRect(x: 1512, y: -200, width: 2560, height: 1440),
    visibleFrame: SnapRect(x: 1512, y: -200, width: 2560, height: 1416),
    isPrimary: false
  )

  // Secondary display stacked directly above primary.
  private static let secondaryAbove = SnapDisplay(
    id: "above",
    frame: SnapRect(x: 0, y: 982, width: 1920, height: 1080),
    visibleFrame: SnapRect(x: 0, y: 982, width: 1920, height: 1056),
    isPrimary: false
  )

  @Test("AppKit <-> AX Y-flip conversion is exact and self-inverse across displays")
  func yFlipRoundTrip() {
    let primaryHeight = Self.primary.frame.height

    // Primary visibleFrame: AppKit y=50, height=908 -> top edge at 958, so AX y = 982 - 958 = 24.
    let axPrimary = WindowSnapGeometry.appKitToAX(
      Self.primary.visibleFrame, primaryHeight: primaryHeight)
    #expect(axPrimary == SnapRect(x: 0, y: 24, width: 1512, height: 908))
    #expect(
      WindowSnapGeometry.axToAppKit(axPrimary, primaryHeight: primaryHeight)
        == Self.primary.visibleFrame)

    // Secondary visibleFrame: AppKit y=-200, height=1416 -> top at 1216, AX y = 982 - 1216 = -234.
    let axSecondary = WindowSnapGeometry.appKitToAX(
      Self.secondaryRight.visibleFrame, primaryHeight: primaryHeight)
    #expect(axSecondary == SnapRect(x: 1512, y: -234, width: 2560, height: 1416))
    #expect(
      WindowSnapGeometry.axToAppKit(axSecondary, primaryHeight: primaryHeight)
        == Self.secondaryRight.visibleFrame)
  }

  @Test("All 10 snap zones partition odd-sized visibleFrames with zero gaps")
  func oddPixelZeroGapPartitioning() {
    let oddVisible = SnapRect(x: 10, y: 35, width: 1441, height: 901)

    let left = WindowSnapGeometry.targetAppKitRect(for: .leftHalf, in: oddVisible)
    let right = WindowSnapGeometry.targetAppKitRect(for: .rightHalf, in: oddVisible)
    #expect(left.maxX == right.minX)
    #expect(left.width + right.width == oddVisible.width)

    let top = WindowSnapGeometry.targetAppKitRect(for: .topHalf, in: oddVisible)
    let bottom = WindowSnapGeometry.targetAppKitRect(for: .bottomHalf, in: oddVisible)
    #expect(bottom.maxY == top.minY)
    #expect(top.height + bottom.height == oddVisible.height)

    let tl = WindowSnapGeometry.targetAppKitRect(for: .topLeftQuarter, in: oddVisible)
    let tr = WindowSnapGeometry.targetAppKitRect(for: .topRightQuarter, in: oddVisible)
    let bl = WindowSnapGeometry.targetAppKitRect(for: .bottomLeftQuarter, in: oddVisible)
    let br = WindowSnapGeometry.targetAppKitRect(for: .bottomRightQuarter, in: oddVisible)
    #expect(tl.maxX == tr.minX)
    #expect(bl.maxX == br.minX)
    #expect(bl.maxY == tl.minY)
    #expect(br.maxY == tr.minY)
    #expect(tl.width + tr.width == oddVisible.width)
    #expect(bl.height + tl.height == oddVisible.height)

    let maxRect = WindowSnapGeometry.targetAppKitRect(for: .maximize, in: oddVisible)
    #expect(maxRect == oddVisible)

    let center = WindowSnapGeometry.targetAppKitRect(for: .center, in: oddVisible)
    #expect(center.minX >= oddVisible.minX && center.maxX <= oddVisible.maxX)
    #expect(center.minY >= oddVisible.minY && center.maxY <= oddVisible.maxY)
  }

  @Test("Target display picks maximum overlap and falls back to primary on zero intersection")
  func multiDisplaySelection() {
    let displays = [Self.secondaryRight, Self.primary]
    // Mostly on secondary display in AX coords.
    let windowAX = SnapRect(x: 1600, y: 0, width: 800, height: 600)
    let snappedRight = WindowSnapGeometry.snapTargetAXRect(
      for: .leftHalf, windowAXFrame: windowAX, displays: displays)
    #expect(snappedRight == SnapRect(x: 1512, y: -234, width: 1280, height: 1416))

    // Completely off-screen -> falls back to primary display (not array index 0!).
    let offscreenAX = SnapRect(x: -5000, y: -5000, width: 300, height: 300)
    let snappedFallback = WindowSnapGeometry.snapTargetAXRect(
      for: .maximize, windowAXFrame: offscreenAX, displays: displays)
    #expect(snappedFallback == SnapRect(x: 0, y: 24, width: 1512, height: 908))
  }

  @Test("Drag-to-top ignores edges shared with a monitor stacked above")
  func dragToTopStackedDisplay() {
    let stacked = [Self.primary, Self.secondaryAbove]
    // Top edge of primary is shared with secondaryAbove -> must return nil.
    #expect(WindowSnapGeometry.dragToTopZone(pointX: 700, pointY: 980, in: stacked) == nil)
    // Exposed top edge of secondaryAbove -> left / maximize / right.
    #expect(WindowSnapGeometry.dragToTopZone(pointX: 100, pointY: 2058, in: stacked) == .leftHalf)
    #expect(WindowSnapGeometry.dragToTopZone(pointX: 960, pointY: 2058, in: stacked) == .maximize)
    #expect(
      WindowSnapGeometry.dragToTopZone(pointX: 1850, pointY: 2058, in: stacked) == .rightHalf)
  }

  @Test("Drag-to-top defaults OFF, AX is requested lazily, and stop() releases watcher")
  @MainActor
  func lazyAXAndDragWatcherLifecycle() async {
    let host = WindowSnappingFakeHost()
    let context = PluginContext(
      manifest: WindowSnappingPlugin.manifest, host: host, store: InMemoryStore())
    let snapper = WindowSnappingFakeSnapper(
      displays: [Self.primary],
      currentFrame: .success(SnapRect(x: 100, y: 100, width: 600, height: 400))
    )
    let permissions = WindowSnappingFakePermissions(trusted: false, promptResult: true)
    let watcher = WindowSnappingFakeWatcher()
    let plugin = WindowSnappingPlugin(
      snapper: snapper, permissions: permissions, dragWatcher: watcher)

    plugin.start(context: context)
    #expect(permissions.trustedChecks == 0)
    #expect(permissions.promptCount == 0)
    #expect(watcher.startCount == 0)
    #expect(plugin.model?.isDragToTopEnabled == false)
    #expect(host.commands.count == SnapZone.allCases.count)

    // User action requests AX lazily and snaps.
    let snapped = await plugin.model?.snap(.leftHalf)
    #expect(snapped == true)
    #expect(permissions.promptCount == 1)
    #expect(snapper.writtenFrames == [SnapRect(x: 0, y: 24, width: 756, height: 908)])

    // Enabling drag-to-top starts watcher; stop() releases it synchronously.
    await plugin.model?.setDragToTopEnabled(true)
    #expect(plugin.model?.isDragToTopEnabled == true)
    #expect(watcher.isRunning)

    plugin.stop()
    #expect(!watcher.isRunning)
    #expect(watcher.stopCount == 1)
    #expect(host.commands.isEmpty)
  }
}
