import Foundation
import NotchTestSupport
import Testing

@testable import NotchCore
@testable import NotchPluginSDK

@Suite("Compact visualizer SDK & host lifecycle")
struct CompactVisualizerTests {
  private static let display = DisplayMetrics(
    id: 1,
    frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
    safeAreaTop: 32,
    auxiliaryLeftWidth: 771.5,
    auxiliaryRightWidth: 771.5,
    isBuiltIn: true,
    stableID: "BUILT-IN-VIZ",
    name: "Built-in Display"
  )

  // MARK: AudioVisualizerSpec

  @Test func specClampsBarCountAndDefaultsToFive() {
    let defaultSpec = AudioVisualizerSpec(source: .decorative)
    #expect(defaultSpec.barCount == 5)
    #expect(AudioVisualizerSpec(source: .decorative, barCount: -10).barCount == 3)
    #expect(AudioVisualizerSpec(source: .decorative, barCount: 0).barCount == 3)
    #expect(AudioVisualizerSpec(source: .decorative, barCount: 2).barCount == 3)
    #expect(AudioVisualizerSpec(source: .decorative, barCount: 3).barCount == 3)
    #expect(AudioVisualizerSpec(source: .decorative, barCount: 8).barCount == 8)
    #expect(AudioVisualizerSpec(source: .decorative, barCount: 9).barCount == 8)
    #expect(AudioVisualizerSpec(source: .decorative, barCount: 99).barCount == 8)
  }

  @Test func liveActivityEqualityIncludesVisualizerSpec() {
    let a = LiveActivity(
      key: "viz",
      title: "Visualizer",
      systemImage: "waveform",
      content: .audioVisualizer(AudioVisualizerSpec(source: .live(channelKey: "ch"), barCount: 5)),
      priority: .ambient,
      relevantContexts: []
    )
    let b = LiveActivity(
      key: "viz",
      title: "Visualizer",
      systemImage: "waveform",
      content: .audioVisualizer(AudioVisualizerSpec(source: .live(channelKey: "ch"), barCount: 5)),
      priority: .ambient,
      relevantContexts: []
    )
    let c = LiveActivity(
      key: "viz",
      title: "Visualizer",
      systemImage: "waveform",
      content: .audioVisualizer(AudioVisualizerSpec(source: .decorative, barCount: 5)),
      priority: .ambient,
      relevantContexts: []
    )
    #expect(a == b)
    #expect(a.hashValue == b.hashValue)
    #expect(a != c)
  }

  // MARK: AudioLevelSink

  @Test func sinkClampsSanitizesBoundsChecksAndClears() {
    let sink = AudioLevelSink()
    for index in 0..<AudioLevelSink.maxBars {
      #expect(sink.load(bar: index) == 0)
    }

    sink.store(bar: 0, level: 0.42)
    sink.store(bar: 1, level: -0.5)
    sink.store(bar: 2, level: 2.5)
    sink.store(bar: 3, level: .nan)
    sink.store(bar: 4, level: .infinity)
    sink.store(bar: 5, level: -.infinity)
    sink.store(bar: 6, level: -0.0)
    sink.store(bar: 7, level: 1.0)
    sink.store(bar: -1, level: 0.9)
    sink.store(bar: 8, level: 0.9)

    #expect(sink.load(bar: 0) == 0.42)
    #expect(sink.load(bar: 1) == 0)
    #expect(sink.load(bar: 2) == 1)
    #expect(sink.load(bar: 3) == 0)
    #expect(sink.load(bar: 4) == 0)
    #expect(sink.load(bar: 5) == 0)
    #expect(sink.load(bar: 6).bitPattern == Float(0).bitPattern)
    #expect(sink.load(bar: 7) == 1)
    #expect(sink.load(bar: -1) == 0)
    #expect(sink.load(bar: 8) == 0)

    sink.clear()
    for index in 0..<AudioLevelSink.maxBars {
      #expect(sink.load(bar: index) == 0)
    }
  }

  @Test func sinkConcurrentStressRemainsFiniteAndBounded() async {
    let sink = AudioLevelSink()
    await withTaskGroup(of: Bool.self) { group in
      group.addTask {
        for iteration in 0..<10_000 {
          let raw: Float =
            switch iteration % 5 {
            case 0: Float(iteration % 100) / 100
            case 1: -1.5
            case 2: 2.5
            case 3: .nan
            default: .infinity
            }
          sink.store(bar: iteration % AudioLevelSink.maxBars, level: raw)
          if iteration.isMultiple(of: 250) {
            sink.clear()
          }
        }
        return true
      }
      group.addTask {
        for iteration in 0..<10_000 {
          let value = sink.load(bar: iteration % AudioLevelSink.maxBars)
          if !value.isFinite || value < 0 || value > 1 {
            return false
          }
        }
        return true
      }
      for await ok in group {
        #expect(ok)
      }
    }
  }

  // MARK: Registry & PluginRegistry.release teardown

  @MainActor
  @Test func registryLifecycleAndReplacement() {
    let registry = AudioLevelChannelRegistry()
    let pluginID = PluginID("test.visualizer")
    let id = ContributionID(plugin: pluginID, key: "main")
    var firstEvents: [Bool] = []
    var secondEvents: [Bool] = []

    let firstSink = registry.register(key: "main", from: pluginID) { firstEvents.append($0) }
    firstSink.store(bar: 0, level: 0.75)
    #expect(registry.channelCount == 1)
    #expect(registry.sink(key: "main", from: pluginID) === firstSink)

    registry.updateVisibility([id])
    #expect(firstEvents == [true])
    // Duplicate update does not re-fire.
    registry.updateVisibility([id])
    #expect(firstEvents == [true])

    // Replacing clears old sink and notifies false synchronously.
    let secondSink = registry.register(key: "main", from: pluginID) { secondEvents.append($0) }
    #expect(firstSink.load(bar: 0) == 0)
    #expect(firstEvents == [true, false])
    #expect(registry.sink(key: "main", from: pluginID) === secondSink)

    secondSink.store(bar: 2, level: 0.8)
    registry.unregister(key: "main", from: pluginID)
    #expect(secondSink.load(bar: 2) == 0)
    #expect(secondEvents == [false])
    #expect(registry.sink(key: "main", from: pluginID) == nil)
    #expect(registry.channelCount == 0)
  }

  @MainActor
  @Test func pluginRegistryReleaseSynchronouslyTearsDownChannelsAndClearsSinks() throws {
    let hub = NotchHub(store: InMemoryStore())
    let probe = VisualizerChannelProbe()
    try hub.plugins.register(VisualizerTestPlugin.self) {
      VisualizerTestPlugin(probe: probe)
    }

    let sink = try #require(probe.sink)
    let id = ContributionID(plugin: VisualizerTestPlugin.manifest.id, key: "live")
    sink.store(bar: 1, level: 0.9)
    hub.audioChannels.updateVisibility([id])
    #expect(probe.events == [true])

    hub.plugins.setEnabled(false, for: VisualizerTestPlugin.manifest.id)
    #expect(probe.events == [true, false])
    #expect(sink.load(bar: 1) == 0)
    #expect(hub.audioChannels.sink(key: "live", from: VisualizerTestPlugin.manifest.id) == nil)
    #expect(hub.audioChannels.channelCount == 0)
  }

  @MainActor
  @Test func pluginRegistryFailedStartCleansUpRegisteredChannel() {
    let hub = NotchHub(store: InMemoryStore())
    let probe = VisualizerChannelProbe()
    probe.shouldFailStart = true
    try? hub.plugins.register(VisualizerTestPlugin.self) {
      VisualizerTestPlugin(probe: probe)
    }

    #expect(probe.sink?.load(bar: 0) == 0)
    #expect(probe.events == [false])
    #expect(hub.audioChannels.channelCount == 0)
  }

  @MainActor
  @Test func defaultPluginHostExtensionIsNoOp() {
    let host = DefaultOnlyHost()
    let plugin = PluginID("test.noop")
    let sink = host.registerAudioLevelChannel(key: "k", from: plugin) { _ in }
    sink.store(bar: 0, level: 0.5)
    #expect(sink.load(bar: 0) == 0.5)
    #expect(host.audioLevelSink(key: "k", from: plugin) == nil)
    host.unregisterAudioLevelChannel(key: "k", from: plugin)
    host.unregisterAllAudioLevelChannels(from: plugin)
  }

  // MARK: RFC §5.3 visibility matrix

  @MainActor
  @Test func visibilityMatrixMatchesCompactNotchRules() throws {
    let hub = NotchHub(store: InMemoryStore())
    hub.host.displays = [Self.display]
    hub.settings.values.visibleActivityLimit = 2

    let vizPlugin = PluginID("test.viz")
    let timerPlugin = PluginID("test.timer")
    let calPlugin = PluginID("test.cal")
    let vizChannel = ContributionID(plugin: vizPlugin, key: "live")
    let probeHost = VisualizerChannelProbe()
    let vizSink = hub.audioChannels.register(key: "live", from: vizPlugin) {
      probeHost.events.append($0)
    }

    let vizActivity = LiveActivity(
      key: "viz",
      title: "Visualizer",
      systemImage: "waveform",
      content: .audioVisualizer(
        AudioVisualizerSpec(source: .live(channelKey: "live"), barCount: 5)
      ),
      priority: .ambient,
      relevantContexts: []
    )
    let standardA = LiveActivity(
      key: "a", title: "Timer", systemImage: "timer", content: .text("5m"), priority: .standard)
    let standardB = LiveActivity(
      key: "b", title: "Meeting", systemImage: "video", content: .text("Now"), priority: .standard)

    // Slot 0 in compact mode -> visible.
    hub.activities.publish(vizActivity, from: vizPlugin, category: .media)
    #expect(hub.visibleCompactAudioVisualizerChannels == [vizChannel])
    hub.syncAudioVisualizerVisibility()
    #expect(probeHost.events == [true])

    // Slot 1 (others.count == 1) -> visible.
    hub.activities.publish(standardA, from: timerPlugin, category: .productivity)
    #expect(hub.visibleCompactAudioVisualizerChannels == [vizChannel])

    // visibleActivityLimit == 1 with another activity in slot 0 -> hidden.
    hub.settings.values.visibleActivityLimit = 1
    #expect(hub.visibleCompactAudioVisualizerChannels.isEmpty)

    // visibleActivityLimit == 2 with 2 higher activities -> evicted (hidden).
    hub.settings.values.visibleActivityLimit = 2
    hub.activities.publish(standardB, from: calPlugin, category: .productivity)
    #expect(hub.visibleCompactAudioVisualizerChannels.isEmpty)
    hub.syncAudioVisualizerVisibility()
    #expect(probeHost.events == [true, false])

    // visibleActivityLimit == 3 and visible.count == 3 -> others.count == 2 icon collapse -> hidden.
    hub.settings.values.visibleActivityLimit = 3
    #expect(hub.visibleCompactAudioVisualizerChannels.isEmpty)

    // Back to 2 visible items so visualizer is in slot 1 again.
    hub.activities.end(key: "b", from: calPlugin)
    hub.settings.values.visibleActivityLimit = 2
    #expect(hub.visibleCompactAudioVisualizerChannels == [vizChannel])

    // Expanded and Command Palette modes suppress the visualizer.
    hub.host.expand()
    #expect(hub.visibleCompactAudioVisualizerChannels.isEmpty)
    hub.host.openCommandPalette()
    #expect(hub.visibleCompactAudioVisualizerChannels.isEmpty)
    hub.host.collapse()
    #expect(hub.visibleCompactAudioVisualizerChannels == [vizChannel])

    // Focus filter hiding .media or .ambient suppresses it.
    hub.focusPolicy = FocusFilterPolicy(hiddenCategories: [.media])
    #expect(hub.visibleCompactAudioVisualizerChannels.isEmpty)
    hub.focusPolicy = FocusFilterPolicy(minimumPriority: .standard)
    #expect(hub.visibleCompactAudioVisualizerChannels.isEmpty)
    hub.focusPolicy = .unrestricted
    #expect(hub.visibleCompactAudioVisualizerChannels == [vizChannel])

    // Per-display hidden plugin suppresses it.
    hub.settings.setConfiguration(
      DisplayConfiguration(hiddenPlugins: [vizPlugin.rawValue]),
      forDisplay: Self.display.stableID
    )
    #expect(hub.visibleCompactAudioVisualizerChannels.isEmpty)
    hub.settings.setConfiguration(DisplayConfiguration(), forDisplay: Self.display.stableID)
    #expect(hub.visibleCompactAudioVisualizerChannels == [vizChannel])

    // Sleep, screen lock, and Reduce Motion suppress it.
    hub.audioChannels.isDisplaySleeping = true
    #expect(hub.visibleCompactAudioVisualizerChannels.isEmpty)
    hub.audioChannels.isDisplaySleeping = false

    hub.audioChannels.isScreenLocked = true
    #expect(hub.visibleCompactAudioVisualizerChannels.isEmpty)
    hub.audioChannels.isScreenLocked = false

    hub.audioChannels.isReduceMotionEnabled = true
    #expect(hub.visibleCompactAudioVisualizerChannels.isEmpty)
    hub.audioChannels.isReduceMotionEnabled = false

    #expect(hub.visibleCompactAudioVisualizerChannels == [vizChannel])

    // No display (geometry == nil) suppresses it.
    hub.host.displays = []
    #expect(hub.visibleCompactAudioVisualizerChannels.isEmpty)

    vizSink.store(bar: 0, level: 0.5)
    hub.syncAudioVisualizerVisibility()
    #expect(hub.visibleCompactAudioVisualizerChannels.isEmpty)
  }

  @MainActor
  @Test func slotZeroRemainsVisibleEvenWithThreeActivities() {
    let hub = NotchHub(store: InMemoryStore())
    hub.host.displays = [Self.display]
    hub.settings.values.visibleActivityLimit = 3

    let vizPlugin = PluginID("test.viz")
    let vizChannel = ContributionID(plugin: vizPlugin, key: "live")
    let criticalViz = LiveActivity(
      key: "viz",
      title: "Visualizer",
      systemImage: "waveform",
      content: .audioVisualizer(AudioVisualizerSpec(source: .live(channelKey: "live"))),
      priority: .critical
    )
    hub.activities.publish(criticalViz, from: vizPlugin, category: .media)
    hub.activities.publish(
      LiveActivity(key: "1", title: "A", systemImage: "timer", content: .text("1")),
      from: PluginID("test.a")
    )
    hub.activities.publish(
      LiveActivity(key: "2", title: "B", systemImage: "bell", content: .text("2")),
      from: PluginID("test.b")
    )
    #expect(hub.visibleActivities.count == 3)
    #expect(hub.visibleCompactAudioVisualizerChannels == [vizChannel])
  }

  // MARK: Ranking invariant

  @MainActor
  @Test func ambientVisualizerWithEmptyContextsLosesUnderMediaSmartContext() {
    let hub = NotchHub(store: InMemoryStore())
    hub.activities.inferredContext = .media

    let viz = LiveActivity(
      key: "viz",
      title: "Visualizer",
      systemImage: "waveform",
      content: .audioVisualizer(AudioVisualizerSpec(source: .decorative)),
      priority: .ambient,
      relevantContexts: []
    )
    let timer = LiveActivity(
      key: "timer",
      title: "Timer",
      systemImage: "timer",
      content: .text("1:00"),
      priority: .standard,
      relevantContexts: []
    )
    let alert = LiveActivity(
      key: "alert",
      title: "Alert",
      systemImage: "exclamationmark.triangle",
      content: .text("Soon"),
      priority: .timeSensitive,
      relevantContexts: []
    )

    hub.activities.publish(viz, from: PluginID("test.viz"), category: .media)
    hub.activities.publish(timer, from: PluginID("test.timer"), category: .productivity)
    hub.activities.publish(alert, from: PluginID("test.alert"), category: .productivity)

    #expect(hub.activities.ranked.map(\.activity.key) == ["alert", "timer", "viz"])
  }
}

@MainActor
private final class VisualizerChannelProbe {
  var events: [Bool] = []
  var sink: AudioLevelSink?
  var shouldFailStart = false
}

@MainActor
private final class VisualizerTestPlugin: NotchPlugin {
  static let manifest = PluginManifest(
    id: PluginID("test.visualizer-plugin"),
    name: "Visualizer Test",
    summary: "Tests channel teardown.",
    category: .media,
    systemImage: "waveform"
  )

  private enum StartFailure: Error {
    case boom
  }

  private let probe: VisualizerChannelProbe

  init(probe: VisualizerChannelProbe) {
    self.probe = probe
  }

  func start(context: PluginContext) throws {
    let sink = context.registerAudioLevelChannel(key: "live") { [probe] isVisible in
      probe.events.append(isVisible)
    }
    sink.store(bar: 0, level: 0.6)
    probe.sink = sink
    if probe.shouldFailStart {
      throw StartFailure.boom
    }
  }

  func stop() {}
}

@MainActor
private final class DefaultOnlyHost: PluginHost {
  func publish(_ activity: LiveActivity, from plugin: PluginID) {}
  func endActivity(key: String, from plugin: PluginID) {}
  func setCommands(_ commands: [PluginCommand], from plugin: PluginID) {}
}
