import Foundation

/// Services the host provides to every active plugin.
@MainActor
public protocol PluginHost: AnyObject {
  /// Publishes or updates a Live Activity owned by `plugin`.
  func publish(_ activity: LiveActivity, from plugin: PluginID)
  /// Withdraws the Live Activity identified by `key` for `plugin`.
  func endActivity(key: String, from plugin: PluginID)
  /// Replaces all Command Palette actions registered by `plugin`.
  func setCommands(_ commands: [PluginCommand], from plugin: PluginID)
  /// Registers an in-process audio level channel owned by `plugin`.
  func registerAudioLevelChannel(
    key: String,
    from plugin: PluginID,
    onVisibilityChanged: @escaping @MainActor (Bool) -> Void
  ) -> AudioLevelSink
  /// Returns the registered audio level sink for `key` on `plugin`, if any.
  func audioLevelSink(key: String, from plugin: PluginID) -> AudioLevelSink?
  /// Unregisters the audio level channel identified by `key` for `plugin`.
  func unregisterAudioLevelChannel(key: String, from plugin: PluginID)
  /// Unregisters every audio level channel owned by `plugin`, clearing each sink and notifying
  /// `onVisibilityChanged(false)` synchronously.
  func unregisterAllAudioLevelChannels(from plugin: PluginID)
  /// Opens Settings › Plugins focused on `plugin`, optionally explaining why it needs attention.
  func openPluginSettings(for plugin: PluginID, reason: String?)
}

@MainActor
extension PluginHost {
  public func registerAudioLevelChannel(
    key: String,
    from plugin: PluginID,
    onVisibilityChanged: @escaping @MainActor (Bool) -> Void
  ) -> AudioLevelSink {
    AudioLevelSink()
  }

  public func audioLevelSink(key: String, from plugin: PluginID) -> AudioLevelSink? {
    nil
  }

  public func unregisterAudioLevelChannel(key: String, from plugin: PluginID) {}

  public func unregisterAllAudioLevelChannels(from plugin: PluginID) {}

  public func openPluginSettings(for plugin: PluginID, reason: String?) {}
}

/// Errors thrown by ``PluginContext`` when a plugin violates lifecycle or permission rules.
public enum PluginContextError: Error, Equatable {
  /// The plugin is disabled, or was disabled while the request was pending.
  case inactive
  /// The requested permission is not listed in ``PluginManifest/permissions``.
  case undeclaredPermission(PluginPermission)
}

/// A plugin's only route to the host, valid for one enable/disable cycle.
///
/// After the plugin is disabled the context turns inert, so work that outlives its cancellation
/// cannot bring back a Live Activity, a command or a permission prompt.
@MainActor
public final class PluginContext {
  /// Manifest of the plugin that owns this context.
  public let manifest: PluginManifest
  /// Whether this context is still bound to an active enable/disable cycle.
  public private(set) var isActive = true

  private let host: any PluginHost
  private let store: any KeyValueStore
  private var tasks: [UUID: Task<Void, Never>] = [:]

  /// Creates a context bound to a single activation of `manifest`.
  public init(manifest: PluginManifest, host: any PluginHost, store: any KeyValueStore) {
    self.manifest = manifest
    self.host = host
    self.store = store
  }

  // MARK: Live Activities and commands

  /// Adds the activity, or updates the one that has the same key. Ignored once inactive.
  public func publish(_ activity: LiveActivity) {
    guard isActive else { return }
    host.publish(activity, from: manifest.id)
  }

  /// Removes the activity identified by `key`, if present. Ignored once inactive.
  public func endActivity(key: String) {
    guard isActive else { return }
    host.endActivity(key: key, from: manifest.id)
  }

  /// Replaces all of the plugin's Command Palette actions. Ignored once inactive.
  public func setCommands(_ commands: [PluginCommand]) {
    guard isActive else { return }
    host.setCommands(commands, from: manifest.id)
  }

  /// Registers an in-process audio level channel and returns its lock-free sink.
  ///
  /// When inactive, returns an unattached sink without calling the host.
  public func registerAudioLevelChannel(
    key: String,
    onVisibilityChanged: @escaping @MainActor (Bool) -> Void
  ) -> AudioLevelSink {
    guard isActive else { return AudioLevelSink() }
    return host.registerAudioLevelChannel(
      key: key,
      from: manifest.id,
      onVisibilityChanged: onVisibilityChanged
    )
  }

  /// Looks up the active audio level sink registered for `key`, if any.
  public func audioLevelSink(key: String) -> AudioLevelSink? {
    guard isActive else { return nil }
    return host.audioLevelSink(key: key, from: manifest.id)
  }

  /// Unregisters the audio level channel identified by `key`. Ignored once inactive.
  public func unregisterAudioLevelChannel(key: String) {
    guard isActive else { return }
    host.unregisterAudioLevelChannel(key: key, from: manifest.id)
  }

  /// Opens Settings › Plugins with `plugin` (or this plugin if `nil`) expanded, optionally showing
  /// `reason` as guidance. Ignored once inactive.
  public func openPluginSettings(for plugin: PluginID? = nil, reason: String? = nil) {
    guard isActive else { return }
    host.openPluginSettings(for: plugin ?? manifest.id, reason: reason)
  }

  // MARK: Structured background work

  /// Runs `operation` in a task that is cancelled when the plugin is disabled.
  ///
  /// `operation` must respond to cancellation. It never starts if the context is inactive.
  @discardableResult
  public func run(_ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
    guard isActive else { return Task {} }
    let id = UUID()
    let task = Task { [weak self] in
      if !Task.isCancelled {
        await operation()
      }
      self?.tasks[id] = nil
    }
    tasks[id] = task
    return task
  }

  // MARK: Permissions

  /// Runs a permission prompt on behalf of an active plugin that declared the permission.
  ///
  /// The plugin supplies the prompt, for example `AVCaptureDevice.requestAccess(for: .video)`,
  /// so the host never links privacy-sensitive frameworks.
  public func requestAccess(
    to permission: PluginPermission,
    using prompt: @MainActor () async throws -> Bool
  ) async throws -> Bool {
    guard isActive else { throw PluginContextError.inactive }
    guard manifest.permissions.contains(permission) else {
      throw PluginContextError.undeclaredPermission(permission)
    }
    let isGranted = try await prompt()
    guard isActive else { throw PluginContextError.inactive }
    return isGranted
  }

  // MARK: Preferences

  /// Reads a preference from the plugin's own namespace.
  public func preference<Value: Decodable>(
    _ type: Value.Type = Value.self,
    forKey key: String
  ) -> Value? {
    store.value(type, forKey: namespaced(key))
  }

  /// Writes a preference to the plugin's own namespace.
  public func setPreference(_ value: some Encodable, forKey key: String) throws {
    guard isActive else { throw PluginContextError.inactive }
    try store.setValue(value, forKey: namespaced(key))
  }

  /// Removes a preference from the plugin's own namespace.
  ///
  /// Without this a plugin that clears an optional value has to write a JSON `null` and teach every
  /// reader to treat it as absent. `KeyValueStore.setData(_:forKey:)` already accepts `nil` to
  /// remove, so the gap was only here.
  public func removePreference(forKey key: String) throws {
    guard isActive else { throw PluginContextError.inactive }
    store.setData(nil, forKey: namespaced(key))
  }

  private func namespaced(_ key: String) -> String {
    "plugin.\(manifest.id).\(key)"
  }

  // MARK: Host lifecycle

  var runningTaskCount: Int { tasks.count }

  /// Cancels all tasks and makes the context permanently inert.
  package func invalidate() {
    isActive = false
    for task in tasks.values {
      task.cancel()
    }
    tasks.removeAll()
  }
}
