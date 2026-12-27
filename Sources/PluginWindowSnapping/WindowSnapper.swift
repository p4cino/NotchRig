import Foundation

/// Persisted settings for Window Snapping.
///
/// The optional drag-to-top-edge watcher is strictly OFF by default.
public struct WindowSnappingConfiguration: Codable, Hashable, Sendable {
  public var isDragToTopEnabled: Bool

  public init(isDragToTopEnabled: Bool = false) {
    self.isDragToTopEnabled = isDragToTopEnabled
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.isDragToTopEnabled =
      try container.decodeIfPresent(Bool.self, forKey: .isDragToTopEnabled) ?? false
  }
}

/// Typed result/failure reasons returned by `WindowSnapper`.
public enum WindowSnapError: Error, Hashable, Sendable, CustomStringConvertible {
  case noFocusedWindow
  case selfWindowSkipped
  case windowMinimized
  case windowFullScreen
  case windowNotResizable
  case noDisplaysAvailable
  case accessibilityWriteFailed

  public var description: String {
    switch self {
    case .noFocusedWindow: "No focused window to snap."
    case .selfWindowSkipped: "Notch Hub does not snap its own window."
    case .windowMinimized: "Restore the minimized window before snapping."
    case .windowFullScreen: "Exit full-screen mode before snapping this window."
    case .windowNotResizable: "The focused window does not support resizing."
    case .noDisplaysAvailable: "No display information is available."
    case .accessibilityWriteFailed: "macOS could not move or resize the focused window."
    }
  }
}

/// Accessibility trust probe & lazy prompt abstraction.
public protocol WindowSnapPermissionClient: Sendable {
  func isTrusted() -> Bool
  func requestAccess() -> Bool
}

/// Moves and inspects the focused window behind a protocol so geometry and control flow are tested
/// cleanly on Linux.
public protocol WindowSnapper: Sendable {
  func displays() -> [SnapDisplay]
  func focusedWindowFrame() -> Result<SnapRect, WindowSnapError>
  func setFocusedWindowFrame(_ frame: SnapRect) -> Result<Void, WindowSnapError>
}

/// Optional drag-to-top-edge global mouse watcher. OFF by default and released synchronously in
/// `stop()`.
@MainActor
public protocol DragToTopWatcher: AnyObject {
  func start(onTopEdgeDrag: @escaping @MainActor @Sendable (SnapZone) -> Void)
  func stop()
}
