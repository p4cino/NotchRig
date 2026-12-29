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
  /// Whether the Command Palette was opened while the notch was expanded, so dismissal can return
  /// to the plugin view instead of collapsing to compact.
  public private(set) var openedCommandPaletteFromExpanded = false
  /// Tab the user chose, preserved across collapse and re-expand, or nil until the user picks one.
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
    openedCommandPaletteFromExpanded = (mode == .expanded)
    mode = .commandPalette
    fileDropChoices = []
  }

  /// Returns to `.expanded` when the Command Palette was opened from it, or collapses otherwise.
  public func dismissCommandPalette() {
    if openedCommandPaletteFromExpanded {
      mode = .expanded
      openedCommandPaletteFromExpanded = false
      fileDropChoices = []
    } else {
      collapse()
    }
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
    openedCommandPaletteFromExpanded = false
    fileDropChoices = []
  }
}
