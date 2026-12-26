import Foundation

/// Adopted by plugins that accept files dropped on the notch.
///
/// While such a plugin is active, dragging files over the notch expands it and selects the plugin.
@MainActor
public protocol FileDropReceiver: NotchPlugin {
  /// Called once per drop with at least one file URL. The files stay where they are and may be
  /// moved or deleted at any time.
  func receiveDroppedFiles(_ urls: [URL])
}
