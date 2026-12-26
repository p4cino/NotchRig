#if os(macOS)
  import SwiftUI
#endif

/// A self-contained Notch Hub feature.
///
/// The host creates an instance when the plugin is enabled and releases it when the plugin is
/// disabled, so a disabled plugin occupies no memory beyond its manifest and factory.
@MainActor
public protocol NotchPlugin: AnyObject {
  static var manifest: PluginManifest { get }

  /// Begins work. Launch every background task through `context.run(_:)`, and do not request
  /// macOS permissions here: wait for the user's first use of the feature.
  ///
  /// If this throws, the host releases everything the plugin obtained from `context` and drops
  /// the instance without calling `stop()`.
  func start(context: PluginContext) throws

  /// Releases resources the host cannot see, such as observers, file watchers and subprocesses.
  ///
  /// `context` is still usable during this call. Once it returns, the host cancels the plugin's
  /// tasks and removes its commands and Live Activities.
  func stop()

  #if os(macOS)
    /// Content of the plugin's tab in the expanded notch, or `nil` if it has none.
    func makeExpandedView() -> AnyView?

    /// Content of the plugin's section in Settings › Plugins, or `nil` if it has none.
    func makeSettingsView() -> AnyView?
  #endif
}

#if os(macOS)
  extension NotchPlugin {
    public func makeExpandedView() -> AnyView? { nil }
    public func makeSettingsView() -> AnyView? { nil }
  }
#endif
