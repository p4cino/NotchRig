import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import NotchCore

#if os(macOS)
  import AppIntents
  import Foundation
#endif

@MainActor
struct FocusFilterTests {
  private let spotify = PluginID("test.spotify")
  private let slack = PluginID("test.slack")
  private let jira = PluginID("test.jira")
  private let calendar = PluginID("test.calendar")

  private let spotifyManifest = PluginManifest(
    id: PluginID("test.spotify"),
    name: "Spotify",
    summary: "Playback.",
    category: .media,
    systemImage: "music.note"
  )

  private let jiraManifest = PluginManifest(
    id: PluginID("test.jira"),
    name: "Jira",
    summary: "Issues.",
    category: .developer,
    systemImage: "checklist"
  )

  @Test func unrestrictedPolicyAllowsEverything() {
    let policy = FocusFilterPolicy.unrestricted
    #expect(!policy.isRestricted)
    #expect(policy.allows(spotifyManifest))
    #expect(policy.allows(plugin: spotify, category: nil))
    #expect(policy.allows(.stub("ambient", priority: .ambient)))
    #expect(policy.allows(.stub("song", priority: .ambient), from: spotify, category: .media))
  }

  @Test func isRestrictedDetectsAnyRestriction() {
    #expect(FocusFilterPolicy(minimumPriority: .timeSensitive).isRestricted)
    #expect(FocusFilterPolicy(context: .focus).isRestricted)
    #expect(FocusFilterPolicy(hiddenCategories: [.media]).isRestricted)
    #expect(FocusFilterPolicy(hiddenPlugins: [spotify]).isRestricted)
    #expect(FocusFilterPolicy(allowedPlugins: []).isRestricted)
  }

  @Test func hidesSpecifiedCategories() {
    let policy = FocusFilterPolicy(hiddenCategories: [.media, .communication])

    #expect(!policy.allows(plugin: spotify, category: .media))
    #expect(!policy.allows(spotifyManifest))
    #expect(!policy.allows(plugin: slack, category: .communication))
    #expect(policy.allows(jiraManifest))
    #expect(policy.allows(plugin: calendar, category: nil))
  }

  @Test func hidesSpecifiedPlugins() {
    let policy = FocusFilterPolicy(hiddenPlugins: [spotify])

    #expect(!policy.allows(plugin: spotify, category: nil))
    #expect(!policy.allows(spotifyManifest))
    #expect(policy.allows(jiraManifest))
  }

  @Test func allowlistRestrictsPluginsAndHiddenOverridesAllowlist() {
    let allowOnly = FocusFilterPolicy(allowedPlugins: [spotify, jira])
    #expect(allowOnly.allows(spotifyManifest))
    #expect(allowOnly.allows(jiraManifest))
    #expect(!allowOnly.allows(plugin: calendar, category: .productivity))

    let hiddenPluginOverrides = FocusFilterPolicy(
      hiddenPlugins: [spotify],
      allowedPlugins: [spotify, jira]
    )
    #expect(!hiddenPluginOverrides.allows(spotifyManifest))
    #expect(hiddenPluginOverrides.allows(jiraManifest))

    let hiddenCategoryOverrides = FocusFilterPolicy(
      hiddenCategories: [.media],
      allowedPlugins: [spotify, jira]
    )
    #expect(!hiddenCategoryOverrides.allows(spotifyManifest))
    #expect(hiddenCategoryOverrides.allows(jiraManifest))

    let emptyAllowlist = FocusFilterPolicy(allowedPlugins: [])
    #expect(!emptyAllowlist.allows(spotifyManifest))
    #expect(!emptyAllowlist.allows(.stub("song"), from: spotify, category: .media))
  }

  @Test func minimumPriorityAndCriticalBypass() {
    let policy = FocusFilterPolicy(
      minimumPriority: .timeSensitive,
      hiddenCategories: [.communication],
      hiddenPlugins: [slack],
      allowedPlugins: []
    )

    #expect(!policy.allows(.stub("ambient", priority: .ambient)))
    #expect(!policy.allows(.stub("standard", priority: .standard)))
    #expect(policy.allows(.stub("urgent", priority: .timeSensitive)))
    #expect(policy.allows(.stub("call", priority: .critical)))

    #expect(
      !policy.allows(.stub("dm", priority: .timeSensitive), from: slack, category: .communication)
    )
    #expect(
      policy.allows(.stub("call", priority: .critical), from: slack, category: .communication)
    )
  }

  @Test func coordinatorFiltersByCategoryAndPluginAndRestoresCleanly() {
    let settings = NotchSettings(store: InMemoryStore())
    let coordinator = LiveActivityCoordinator(settings: settings)

    coordinator.publish(.stub("song"), from: spotify, category: .media)
    coordinator.publish(
      .stub("dm", priority: .timeSensitive),
      from: slack,
      category: .communication
    )
    coordinator.publish(.stub("call", priority: .critical), from: slack, category: .communication)
    coordinator.publish(.stub("ticket"), from: jira, category: .developer)

    coordinator.focusPolicy = FocusFilterPolicy(hiddenCategories: [.media, .communication])
    #expect(coordinator.ranked.map(\.id.key) == ["call", "ticket"])

    coordinator.focusPolicy = FocusFilterPolicy(hiddenPlugins: [jira])
    #expect(coordinator.ranked.map(\.id.key) == ["call", "dm", "song"])

    coordinator.focusPolicy = FocusFilterPolicy(allowedPlugins: [jira])
    #expect(coordinator.ranked.map(\.id.key) == ["call", "ticket"])

    coordinator.focusPolicy = .unrestricted
    #expect(coordinator.ranked.map(\.id.key) == ["call", "dm", "ticket", "song"])
  }

  @Test func coordinatorPreservesCategoryOnUpdateAndFillsWhenNil() {
    let settings = NotchSettings(store: InMemoryStore())
    let coordinator = LiveActivityCoordinator(settings: settings)

    coordinator.publish(.stub("song"), from: spotify, category: .media)
    coordinator.publish(.stub("song", priority: .timeSensitive), from: spotify, category: nil)
    #expect(coordinator.ranked.first?.category == .media)

    coordinator.publish(.stub("anon"), from: calendar, category: nil)
    #expect(coordinator.ranked.first { $0.id.key == "anon" }?.category == nil)

    coordinator.publish(.stub("anon"), from: calendar, category: .productivity)
    #expect(coordinator.ranked.first { $0.id.key == "anon" }?.category == .productivity)

    coordinator.focusPolicy = FocusFilterPolicy(hiddenCategories: [.media, .productivity])
    #expect(coordinator.ranked.isEmpty)
  }

  @Test func pluginRegistryPropagatesManifestCategoryToCoordinator() throws {
    let settings = NotchSettings(store: InMemoryStore())
    let activities = LiveActivityCoordinator(settings: settings)
    let commands = CommandPaletteRegistry()
    let registry = PluginRegistry(
      settings: settings,
      activities: activities,
      commands: commands,
      store: InMemoryStore()
    )
    let probe = Probe()

    try registry.register(ProbePlugin.self) { ProbePlugin(probe: probe) }
    #expect(activities.ranked.first?.category == .system)

    activities.focusPolicy = FocusFilterPolicy(hiddenCategories: [.system])
    #expect(activities.ranked.isEmpty)

    activities.focusPolicy = .unrestricted
    #expect(activities.ranked.map(\.id.plugin) == [ProbePlugin.manifest.id])
  }

  #if os(macOS)
    @Test func intentDefaultsToUnrestrictedPolicy() {
      let intent = NotchFocusFilterIntent()
      #expect(intent.policy == .unrestricted)
      #expect(!intent.policy.isRestricted)
      #expect(
        String(localized: intent.displayRepresentation.title) == "All plugins and activities"
      )
    }

    @Test func intentMapsParametersToPolicyAndDisplayRepresentation() {
      let intent = NotchFocusFilterIntent()
      intent.timeSensitiveOnly = true
      intent.context = .focus
      intent.hiddenCategories = [.media, .communication]
      intent.hiddenPlugins = [
        FocusPluginEntity(id: "test.slack", name: "Slack", systemImage: "bubble")
      ]
      intent.allowedPlugins = [
        FocusPluginEntity(id: "test.jira", name: "Jira", systemImage: "checklist")
      ]

      #expect(
        intent.policy
          == FocusFilterPolicy(
            minimumPriority: .timeSensitive,
            context: .focus,
            hiddenCategories: [.media, .communication],
            hiddenPlugins: [slack],
            allowedPlugins: [jira]
          )
      )

      let summary = String(localized: intent.displayRepresentation.title)
      #expect(
        summary
          == "Time-sensitive only · Deep Focus · Hide Media, Communication · Hide Slack · Only Jira"
      )
    }

    @Test func intentTreatsEmptyAllowedPluginsAsNil() {
      let intent = NotchFocusFilterIntent()
      intent.allowedPlugins = []

      #expect(intent.policy.allowedPlugins == nil)
      #expect(intent.policy == .unrestricted)
      #expect(
        String(localized: intent.displayRepresentation.title) == "All plugins and activities"
      )
    }

    @Test func intentSummarizesThreeOrMorePluginsByCount() {
      let intent = NotchFocusFilterIntent()
      intent.hiddenPlugins = [
        FocusPluginEntity(id: "a", name: "A", systemImage: "circle"),
        FocusPluginEntity(id: "b", name: "B", systemImage: "circle"),
        FocusPluginEntity(id: "c", name: "C", systemImage: "circle"),
      ]

      #expect(String(localized: intent.displayRepresentation.title) == "Hide 3 plugins")
    }

    @Test func focusPluginEntityInitializesFromManifest() {
      let entity = FocusPluginEntity(manifest: spotifyManifest)
      #expect(entity.id == "test.spotify")
      #expect(entity.name == "Spotify")
      #expect(entity.systemImage == "music.note")
      #expect(entity.pluginID == spotify)
      #expect(String(localized: entity.displayRepresentation.title) == "Spotify")
    }
  #endif
}
