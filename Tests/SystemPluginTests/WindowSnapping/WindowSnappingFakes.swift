import Foundation
import NotchCore
import NotchPluginSDK
import Synchronization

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
