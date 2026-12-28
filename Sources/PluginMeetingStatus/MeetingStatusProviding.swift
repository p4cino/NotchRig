import Foundation

/// What another part of the app may read about the current call. Nothing else is exposed: no app
/// name, no history, no device.
///
/// A plugin cannot import another plugin, so the app that wires them together looks the plugin
/// up (`hub.plugins.activePlugin(MeetingStatusPlugin.manifest.id) as? any MeetingStatusProviding`)
/// and hands the reading to the plugin that wants it.
@MainActor
public protocol MeetingStatusProviding: AnyObject {
  /// Whether a call is in progress: the microphone or the camera was in use long enough, and has
  /// not been idle long enough to end it.
  var isInCall: Bool { get }
  /// When the current call began, or `nil` outside a call.
  var callStartedAt: Date? { get }
}
