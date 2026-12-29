import NotchPluginSDK
import Observation

/// Manages in-process lock-free audio level channels owned by active plugins.
///
/// Channel registration and visibility callbacks are main-actor isolated; audio sample producers
/// only touch the returned ``AudioLevelSink`` atomically without locks or `publish()` calls.
@Observable
@MainActor
public final class AudioLevelChannelRegistry {
  private struct Channel {
    let sink: AudioLevelSink
    let onVisibilityChanged: @MainActor (Bool) -> Void
    var isVisible = false
  }

  /// Whether the host display or system is currently asleep.
  public var isDisplaySleeping = false
  /// Whether the macOS screen is currently locked.
  public var isScreenLocked = false
  /// Whether Reduce Motion is currently enabled in Accessibility settings.
  public var isReduceMotionEnabled = false

  /// Incremented whenever channels are registered or unregistered so visibility observers re-sync.
  package private(set) var revision: UInt64 = 0

  @ObservationIgnored private var channels: [ContributionID: Channel] = [:]

  public init() {}

  /// Number of currently registered channels.
  public var channelCount: Int { channels.count }

  /// Registers or replaces the channel `(plugin, key)` and returns its lock-free sink.
  public func register(
    key: String,
    from plugin: PluginID,
    onVisibilityChanged: @escaping @MainActor (Bool) -> Void
  ) -> AudioLevelSink {
    let id = ContributionID(plugin: plugin, key: key)
    let previous = channels[id]
    let sink = AudioLevelSink()
    channels[id] = Channel(sink: sink, onVisibilityChanged: onVisibilityChanged)
    revision &+= 1
    if let previous {
      previous.sink.clear()
      previous.onVisibilityChanged(false)
    }
    return sink
  }

  /// Looks up the active sink registered for `(plugin, key)`, if any.
  public func sink(key: String, from plugin: PluginID) -> AudioLevelSink? {
    _ = revision
    return channels[ContributionID(plugin: plugin, key: key)]?.sink
  }

  /// Unregisters `(plugin, key)`, clears its sink, and invokes `onVisibilityChanged(false)`
  /// synchronously.
  public func unregister(key: String, from plugin: PluginID) {
    let id = ContributionID(plugin: plugin, key: key)
    guard let removed = channels.removeValue(forKey: id) else { return }
    revision &+= 1
    removed.sink.clear()
    removed.onVisibilityChanged(false)
  }

  /// Unregisters every channel owned by `plugin`, clears each sink, and invokes
  /// `onVisibilityChanged(false)` synchronously.
  public func unregisterAll(from plugin: PluginID) {
    let matchingIDs = channels.keys.filter { $0.plugin == plugin }
    guard !matchingIDs.isEmpty else { return }
    var removed: [Channel] = []
    removed.reserveCapacity(matchingIDs.count)
    for id in matchingIDs {
      if let channel = channels.removeValue(forKey: id) {
        removed.append(channel)
      }
    }
    revision &+= 1
    for channel in removed {
      channel.sink.clear()
      channel.onVisibilityChanged(false)
    }
  }

  /// Reconciles every registered channel against the host's currently visible channel set.
  public func updateVisibility(_ visible: Set<ContributionID>) {
    var pending: [(onVisibilityChanged: @MainActor (Bool) -> Void, isVisible: Bool)] = []
    for (id, var channel) in channels {
      let shouldBeVisible = visible.contains(id)
      guard channel.isVisible != shouldBeVisible else { continue }
      channel.isVisible = shouldBeVisible
      channels[id] = channel
      pending.append((channel.onVisibilityChanged, shouldBeVisible))
    }
    for item in pending {
      item.onVisibilityChanged(item.isVisible)
    }
  }
}
