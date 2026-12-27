import Foundation
import NotchPluginSDK
import Observation

/// Interaction state of the notch window.
@Observable
@MainActor
public final class NotchHostModel {
  public enum Mode: Hashable, Sendable {
    case compact
    case expanded
    case commandPalette
  }

  public private(set) var mode = Mode.compact
  /// Tab the user chose since the notch expanded, or `nil` to let the hub decide.
  public var selectedPlugin: PluginID?
  public var displays: [DisplayMetrics] = []
  /// Last known pointer location in global coordinates. It identifies the active display.
  public var pointer = CGPoint.zero
  /// The plugins the user may drop the files being dragged onto, while there is more than one.
  /// Empty otherwise.
  public internal(set) var fileDropChoices: [FileDropChoice] = []

  public init() {}

  /// Expands a compact notch, on hover or click.
  public func expand() {
    if mode == .compact {
      mode = .expanded
    }
  }

  /// Called once the pointer has been away for long enough. Leaves the Command Palette open, because
  /// the user is typing in it.
  public func pointerExited() {
    if mode == .expanded {
      collapse()
    }
  }

  public func openCommandPalette() {
    mode = .commandPalette
    fileDropChoices = []
  }

  public func toggleCommandPalette() {
    if mode == .commandPalette {
      collapse()
    } else {
      openCommandPalette()
    }
  }

  public func collapse() {
    mode = .compact
    selectedPlugin = nil
    fileDropChoices = []
  }
}
