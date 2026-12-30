import NotchPluginSDK
import Observation

/// Owns the lifecycle of every plugin.
///
/// A plugin instance exists only while the plugin is enabled. Disabling it stops the plugin,
/// cancels its tasks, withdraws its commands and Live Activities, and releases the instance.
@Observable
@MainActor
public final class PluginRegistry {
  public enum State: Equatable, Sendable {
    case disabled
    case active
    case failed(reason: String)
  }

  public struct Entry: Identifiable, Equatable, Sendable {
    public let manifest: PluginManifest
    public fileprivate(set) var state: State

    public var id: PluginID { manifest.id }

    init(manifest: PluginManifest, state: State) {
      self.manifest = manifest
      self.state = state
    }
  }

  public enum RegistrationError: Error, Equatable {
    case duplicateIdentifier(PluginID)
  }

  private struct Activation {
    let plugin: any NotchPlugin
    let context: PluginContext
  }

  /// All registered plugins, in registration order.
  public private(set) var entries: [Entry] = []
  /// Identifiers of currently active plugins that conform to `FileDropReceiver`.
  public private(set) var activeFileDropReceiverIDs: Set<PluginID> = []

  @ObservationIgnored private var indexByID: [PluginID: Int] = [:]
  @ObservationIgnored private var factories: [PluginID: @MainActor () -> any NotchPlugin] = [:]
  @ObservationIgnored private var activations: [PluginID: Activation] = [:]
  @ObservationIgnored private var isActivationDeferred = false
  @ObservationIgnored var openPluginSettingsHandler: (@MainActor (PluginID, String?) -> Void)?
  private let settings: NotchSettings
  private let activities: LiveActivityCoordinator
  private let commands: CommandPaletteRegistry
  private let audioChannels: AudioLevelChannelRegistry
  private let store: any KeyValueStore

  public init(
    settings: NotchSettings,
    activities: LiveActivityCoordinator,
    commands: CommandPaletteRegistry,
    store: any KeyValueStore,
    audioChannels: AudioLevelChannelRegistry = AudioLevelChannelRegistry()
  ) {
    self.settings = settings
    self.activities = activities
    self.commands = commands
    self.audioChannels = audioChannels
    self.store = store
  }

  /// Adds a plugin and starts it if the user has it enabled. `make` is not called for a disabled
  /// plugin.
  public func register<Plugin: NotchPlugin>(
    _ type: Plugin.Type,
    make: @escaping @MainActor () -> Plugin
  ) throws {
    let manifest = type.manifest
    guard factories[manifest.id] == nil else {
      throw RegistrationError.duplicateIdentifier(manifest.id)
    }
    factories[manifest.id] = make
    indexByID[manifest.id] = entries.count
    entries.append(Entry(manifest: manifest, state: .disabled))
    if settings.isEnabled(manifest), !isActivationDeferred {
      activate(manifest)
    }
  }

  /// Registers plugins from now on without starting any, until `resumeActivation()`. Call it before
  /// the first `register`: a plugin that already runs is not stopped by it. The first-run
  /// onboarding uses it so that a plugin the user is about to switch off is never created. Choices
  /// made meanwhile are stored but not applied.
  public func deferActivation() {
    isActivationDeferred = true
  }

  /// Starts every plugin that is enabled and not running, then lets later registrations and
  /// choices take effect at once. Does nothing if activation was not deferred.
  public func resumeActivation() {
    guard isActivationDeferred else { return }
    isActivationDeferred = false
    for entry in entries where entry.state == .disabled && settings.isEnabled(entry.manifest) {
      activate(entry.manifest)
    }
  }

  public func isEnabled(_ plugin: PluginID) -> Bool {
    manifest(of: plugin).map(settings.isEnabled) ?? false
  }

  /// Persists the user's choice and applies it at once. Enabling a plugin that failed to start
  /// tries again.
  public func setEnabled(_ isEnabled: Bool, for plugin: PluginID) {
    guard let manifest = manifest(of: plugin) else { return }
    settings.setEnabled(isEnabled, for: plugin)
    guard !isActivationDeferred else { return }
    if isEnabled {
      activate(manifest)
    } else {
      deactivate(plugin)
    }
  }

  /// The running instance, or `nil` if the plugin is not active.
  public func activePlugin(_ plugin: PluginID) -> (any NotchPlugin)? {
    // Reading `entries` makes observers re-evaluate when the plugin starts or stops.
    guard let index = indexByID[plugin], entries[index].state == .active else { return nil }
    return activations[plugin]?.plugin
  }

  /// Stops every plugin without changing which ones the user has enabled.
  public func shutDown() {
    for entry in entries {
      deactivate(entry.id)
    }
  }

  private func activate(_ manifest: PluginManifest) {
    guard activations[manifest.id] == nil, let make = factories[manifest.id] else { return }
    let plugin = make()
    let context = PluginContext(
      manifest: manifest,
      host: ActivePluginHost(
        manifest: manifest,
        activities: activities,
        commands: commands,
        audioChannels: audioChannels,
        openPluginSettings: { [weak self] plugin, reason in
          self?.openPluginSettingsHandler?(plugin, reason)
        }
      ),
      store: store
    )
    do {
      try plugin.start(context: context)
      activations[manifest.id] = Activation(plugin: plugin, context: context)
      if plugin is any FileDropReceiver {
        activeFileDropReceiverIDs.insert(manifest.id)
      }
      setState(.active, of: manifest.id)
    } catch {
      release(context)
      setState(.failed(reason: String(describing: error)), of: manifest.id)
    }
  }

  private func deactivate(_ plugin: PluginID) {
    if let activation = activations.removeValue(forKey: plugin) {
      if activation.plugin is any FileDropReceiver {
        activeFileDropReceiverIDs.remove(plugin)
      }
      activation.plugin.stop()
      release(activation.context)
    }
    setState(.disabled, of: plugin)
  }

  private func release(_ context: PluginContext) {
    context.invalidate()
    audioChannels.unregisterAll(from: context.manifest.id)
    commands.removeAll(from: context.manifest.id)
    activities.endAll(from: context.manifest.id)
  }

  func manifest(of plugin: PluginID) -> PluginManifest? {
    indexByID[plugin].map { entries[$0].manifest }
  }

  private func setState(_ state: State, of plugin: PluginID) {
    guard let index = indexByID[plugin] else { return }
    entries[index].state = state
  }
}

/// Routes calls from a plugin's context to the core services.
@MainActor
private final class ActivePluginHost: PluginHost {
  private let manifest: PluginManifest
  private let activities: LiveActivityCoordinator
  private let commands: CommandPaletteRegistry
  private let audioChannels: AudioLevelChannelRegistry
  private let openPluginSettingsAction: @MainActor (PluginID, String?) -> Void

  init(
    manifest: PluginManifest,
    activities: LiveActivityCoordinator,
    commands: CommandPaletteRegistry,
    audioChannels: AudioLevelChannelRegistry,
    openPluginSettings: @escaping @MainActor (PluginID, String?) -> Void
  ) {
    self.manifest = manifest
    self.activities = activities
    self.commands = commands
    self.audioChannels = audioChannels
    self.openPluginSettingsAction = openPluginSettings
  }

  func publish(_ activity: LiveActivity, from plugin: PluginID) {
    activities.publish(activity, from: plugin, category: manifest.category)
  }

  func endActivity(key: String, from plugin: PluginID) {
    activities.end(key: key, from: plugin)
  }

  func setCommands(_ commands: [PluginCommand], from plugin: PluginID) {
    self.commands.setCommands(commands, from: plugin)
  }

  func registerAudioLevelChannel(
    key: String,
    from plugin: PluginID,
    onVisibilityChanged: @escaping @MainActor (Bool) -> Void
  ) -> AudioLevelSink {
    audioChannels.register(key: key, from: plugin, onVisibilityChanged: onVisibilityChanged)
  }

  func audioLevelSink(key: String, from plugin: PluginID) -> AudioLevelSink? {
    audioChannels.sink(key: key, from: plugin)
  }

  func unregisterAudioLevelChannel(key: String, from plugin: PluginID) {
    audioChannels.unregister(key: key, from: plugin)
  }

  func unregisterAllAudioLevelChannels(from plugin: PluginID) {
    audioChannels.unregisterAll(from: plugin)
  }

  func openPluginSettings(for plugin: PluginID, reason: String?) {
    openPluginSettingsAction(plugin, reason)
  }
}
