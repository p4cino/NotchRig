import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import NotchCore

#if os(macOS)
  import AppKit
  import SwiftUI
#endif

struct PluginSettingsExpansionTests {
  private let alpha = PluginID("com.example.alpha")
  private let beta = PluginID("com.example.beta")

  @Test func defaultsCollapseAllBuiltInCategoriesAndPlugins() {
    let state = PluginSettingsExpansionState()

    for category in PluginCategory.allCases {
      #expect(!state.isCategoryExpanded(category, isSearching: false))
    }
    #expect(!state.isPluginExpanded(alpha, hasError: false))
    #expect(!state.hasAnyExpanded(categories: PluginCategory.allCases, hasExternalContent: false))
  }

  @Test func toggleCategoryExpandsAndCollapsesIndependently() {
    var state = PluginSettingsExpansionState()

    state.toggleCategory(.developer)
    #expect(state.isCategoryExpanded(.developer, isSearching: false))
    #expect(!state.isCategoryExpanded(.media, isSearching: false))
    #expect(state.hasAnyExpanded(categories: PluginCategory.allCases, hasExternalContent: false))

    state.toggleCategory(.developer)
    #expect(!state.isCategoryExpanded(.developer, isSearching: false))
    #expect(!state.hasAnyExpanded(categories: PluginCategory.allCases, hasExternalContent: false))
  }

  @Test func searchAutoExpandsAndRestoresPreviousStateWhenCleared() {
    var state = PluginSettingsExpansionState()
    state.toggleCategory(.media)

    for category in PluginCategory.allCases {
      #expect(state.isCategoryExpanded(category, isSearching: true))
    }
    #expect(state.isExternalSectionExpanded(isSearching: true, hasExternalContent: false))

    #expect(state.isCategoryExpanded(.media, isSearching: false))
    #expect(!state.isCategoryExpanded(.developer, isSearching: false))
    #expect(!state.isCategoryExpanded(.system, isSearching: false))
    #expect(!state.isExternalSectionExpanded(isSearching: false, hasExternalContent: false))
  }

  @Test func externalSectionDefaultsByContentUntilExplicitlyToggled() {
    var state = PluginSettingsExpansionState()

    #expect(!state.isExternalSectionExpanded(isSearching: false, hasExternalContent: false))
    #expect(state.isExternalSectionExpanded(isSearching: false, hasExternalContent: true))
    #expect(state.hasAnyExpanded(categories: [], hasExternalContent: true))

    state.toggleExternal(hasExternalContent: true)
    #expect(state.hasExplicitlyToggledExternal)
    #expect(!state.isExternalSectionExpanded(isSearching: false, hasExternalContent: true))
    #expect(!state.hasAnyExpanded(categories: [], hasExternalContent: true))

    state.toggleExternal(hasExternalContent: false)
    #expect(state.isExternalSectionExpanded(isSearching: false, hasExternalContent: false))
    #expect(state.hasAnyExpanded(categories: [], hasExternalContent: false))
  }

  @Test func pluginExpansionHonorsManualToggleAndForcesErrorsOpen() {
    var state = PluginSettingsExpansionState()

    #expect(!state.isPluginExpanded(alpha, hasError: false))
    #expect(state.isPluginExpanded(alpha, hasError: true))

    state.setPluginExpanded(true, for: alpha)
    #expect(state.isPluginExpanded(alpha, hasError: false))
    #expect(!state.isPluginExpanded(beta, hasError: false))
    #expect(state.hasAnyExpanded(categories: [], hasExternalContent: false))

    state.setPluginExpanded(false, for: alpha)
    #expect(!state.isPluginExpanded(alpha, hasError: false))
    #expect(state.isPluginExpanded(alpha, hasError: true))
  }

  @Test func expandAllAndCollapseAllUpdateCategoriesExternalAndPlugins() {
    var state = PluginSettingsExpansionState()
    let visible: [PluginCategory] = [.developer, .media]

    state.expandAll(categories: visible)
    #expect(state.isCategoryExpanded(.developer, isSearching: false))
    #expect(state.isCategoryExpanded(.media, isSearching: false))
    #expect(!state.isCategoryExpanded(.system, isSearching: false))
    #expect(state.isExternalSectionExpanded(isSearching: false, hasExternalContent: false))
    #expect(state.hasExplicitlyToggledExternal)
    #expect(state.hasAnyExpanded(categories: visible, hasExternalContent: false))

    state.setPluginExpanded(true, for: alpha)
    state.collapseAll()
    #expect(state.expandedCategories.isEmpty)
    #expect(state.expandedPlugins.isEmpty)
    #expect(!state.isExternalSectionExpanded(isSearching: false, hasExternalContent: true))
    #expect(state.hasExplicitlyToggledExternal)
    #expect(!state.hasAnyExpanded(categories: visible, hasExternalContent: true))
  }

  @Test func revealPluginAndExternalPluginExpandTargetSections() {
    var state = PluginSettingsExpansionState()
    state.revealPlugin(alpha, in: .developer)
    #expect(state.isCategoryExpanded(.developer, isSearching: false))
    #expect(state.isPluginExpanded(alpha, hasError: false))
    #expect(!state.isCategoryExpanded(.system, isSearching: false))
    #expect(!state.isPluginExpanded(beta, hasError: false))

    state.revealExternalPlugin()
    #expect(state.hasExplicitlyToggledExternal)
    #expect(state.isExternalSectionExpanded(isSearching: false, hasExternalContent: false))
  }

  @MainActor
  @Test func settingsNavigationSwitchesTabGeneratesUniqueRequestsAndConsumes() {
    let navigation = SettingsNavigation()
    #expect(navigation.selectedTab == .general)
    #expect(navigation.pendingPluginFocus == nil)
    #expect(navigation.highlightedPlugin == nil)

    navigation.focusPlugin(alpha, reason: "  Turn on Alpha.  ", isCurrentlyEnabled: false)
    let first = navigation.pendingPluginFocus
    #expect(navigation.selectedTab == .plugins)
    #expect(first?.pluginID == alpha)
    #expect(
      navigation.highlightedPlugin
        == HighlightedPluginSettings(
          pluginID: alpha,
          reason: "Turn on Alpha.",
          wasDisabledWhenFocused: true
        ))

    navigation.pluginDidEnable(beta)
    #expect(navigation.highlightedPlugin?.pluginID == alpha)

    navigation.pluginDidEnable(alpha)
    #expect(navigation.highlightedPlugin == nil)

    navigation.focusPlugin(alpha, reason: "   ", isCurrentlyEnabled: true)
    let second = navigation.pendingPluginFocus
    #expect(second?.pluginID == alpha)
    #expect(second?.id != first?.id)
    #expect(
      navigation.highlightedPlugin
        == HighlightedPluginSettings(
          pluginID: alpha,
          reason: nil,
          wasDisabledWhenFocused: false
        ))

    navigation.pluginDidEnable(alpha)
    #expect(navigation.highlightedPlugin?.pluginID == alpha)

    navigation.clearHighlight()
    #expect(navigation.highlightedPlugin == nil)

    if let first {
      navigation.consumePluginFocus(first.id)
      #expect(navigation.pendingPluginFocus == second)
    }
    if let second {
      navigation.consumePluginFocus(second.id)
      #expect(navigation.pendingPluginFocus == nil)
    }
  }

  @MainActor
  @Test func settingsNavigationDismissClearsFocusHighlightAndNotifies() {
    let navigation = SettingsNavigation()
    var dismissed = 0
    navigation.onDismiss = { dismissed += 1 }

    navigation.focusPlugin(alpha, reason: "Enable Alpha.", isCurrentlyEnabled: false)
    #expect(navigation.pendingPluginFocus != nil)
    #expect(navigation.highlightedPlugin != nil)

    navigation.dismiss()
    #expect(navigation.pendingPluginFocus == nil)
    #expect(navigation.highlightedPlugin == nil)
    #expect(dismissed == 1)
  }

  @MainActor
  @Test func settingsNavigationSanitizesAndCapsReason() {
    let navigation = SettingsNavigation()
    let raw = "  Hello\u{0007}\u{202E}\u{200B}\u{2028}\u{2029}\n\rWorld!  "
    navigation.focusPlugin(alpha, reason: raw, isCurrentlyEnabled: false)
    #expect(navigation.highlightedPlugin?.reason == "HelloWorld!")

    navigation.focusPlugin(
      alpha,
      reason: "\u{0000}\u{202E}\u{200B}\u{2028}\u{2029}   ",
      isCurrentlyEnabled: false
    )
    #expect(navigation.highlightedPlugin?.reason == nil)

    let longReason = String(repeating: "a", count: 520)
    navigation.focusPlugin(alpha, reason: longReason, isCurrentlyEnabled: false)
    #expect(navigation.highlightedPlugin?.reason?.count == 400)
    #expect(navigation.highlightedPlugin?.reason == String(repeating: "a", count: 400))
  }

  @MainActor
  @Test func hubAndContextOpenPluginSettingsRespectLifecycle() throws {
    let hub = NotchHub(store: InMemoryStore())
    var presented = 0
    hub.settingsPresenter = { presented += 1 }
    hub.host.expand()

    hub.openPluginSettings(for: alpha, reason: "Enable Alpha first.")
    #expect(presented == 1)
    #expect(hub.host.mode == .compact)
    #expect(hub.settingsNavigation.selectedTab == .plugins)
    #expect(hub.settingsNavigation.pendingPluginFocus?.pluginID == alpha)
    #expect(
      hub.settingsNavigation.highlightedPlugin
        == HighlightedPluginSettings(
          pluginID: alpha,
          reason: "Enable Alpha first.",
          wasDisabledWhenFocused: true
        ))

    // Deactivated plugin contexts cannot trigger settings navigation.
    var opened: [(PluginID, String?)] = []
    let recordingHost = RecordingSettingsHost { opened.append(($0, $1)) }
    let manifest = PluginManifest(
      id: beta, name: "Beta", summary: "Beta", category: .developer, systemImage: "gear")
    let context = PluginContext(manifest: manifest, host: recordingHost, store: InMemoryStore())
    context.openPluginSettings(for: alpha, reason: "Missing setup")
    context.openPluginSettings()
    #expect(opened.count == 2)
    #expect(opened[0].0 == alpha)
    #expect(opened[0].1 == "Missing setup")
    #expect(opened[1].0 == beta)
    #expect(opened[1].1 == nil)

    context.invalidate()
    context.openPluginSettings(for: alpha, reason: "Ignored")
    #expect(opened.count == 2)
  }

  #if os(macOS)
    @MainActor
    @Test func settingsViewHostsAndLaysOutCleanly() throws {
      let hub = NotchHub(store: InMemoryStore())
      let controller = NSHostingController(rootView: SettingsView(hub: hub))
      let size = controller.sizeThatFits(in: CGSize(width: 540, height: 520))
      #expect(size.width > 0)
      #expect(size.height > 0)

      let view = controller.view
      view.frame = NSRect(origin: .zero, size: NSSize(width: 540, height: 520))
      view.layoutSubtreeIfNeeded()
      #expect(view.frame.width == 540)
      #expect(view.frame.height == 520)

      let tabs = try #require(findTabView(in: view))
      #expect(tabs.tabViewItems.count >= 2)
      tabs.selectTabViewItem(at: 1)
      view.layoutSubtreeIfNeeded()
      #expect(tabs.indexOfTabViewItem(try #require(tabs.selectedTabViewItem)) == 1)
    }

    @MainActor
    @Test func settingsViewLaysOutDisabledHighlightedPluginCleanly() throws {
      let hub = NotchHub(store: InMemoryStore())
      try hub.plugins.register(DisabledZeroPermissionPlugin.self) {
        DisabledZeroPermissionPlugin()
      }
      hub.openPluginSettings(
        for: DisabledZeroPermissionPlugin.manifest.id,
        reason: "Turn on Example in Settings › Plugins."
      )

      let controller = NSHostingController(rootView: SettingsView(hub: hub))
      let size = controller.sizeThatFits(in: CGSize(width: 540, height: 520))
      #expect(size.width > 0)
      #expect(size.height > 0)

      let view = controller.view
      view.frame = NSRect(origin: .zero, size: NSSize(width: 540, height: 520))
      view.layoutSubtreeIfNeeded()
      #expect(view.frame.width == 540)
      #expect(view.frame.height == 520)

      let tabs = try #require(findTabView(in: view))
      #expect(tabs.indexOfTabViewItem(try #require(tabs.selectedTabViewItem)) == 1)
    }

    @MainActor
    @Test func settingsWindowControllerWindowWillCloseCallsDismiss() {
      let hub = NotchHub(store: InMemoryStore())
      var dismissed = 0
      hub.settingsNavigation.onDismiss = { dismissed += 1 }
      hub.settingsNavigation.focusPlugin(alpha, reason: "Turn on Alpha.", isCurrentlyEnabled: false)

      let controller = SettingsWindowController(hub: hub) { EmptyView() }
      let notification = Notification(name: NSWindow.willCloseNotification, object: nil)
      controller.windowWillClose(notification)

      #expect(hub.settingsNavigation.highlightedPlugin == nil)
      #expect(hub.settingsNavigation.pendingPluginFocus == nil)
      #expect(dismissed == 1)
    }

    @MainActor
    private func findTabView(in view: NSView) -> NSTabView? {
      if let tabView = view as? NSTabView { return tabView }
      for subview in view.subviews {
        if let found = findTabView(in: subview) { return found }
      }
      return nil
    }
  #endif
}

@MainActor
private final class DisabledZeroPermissionPlugin: NotchPlugin {
  static let manifest = PluginManifest(
    id: PluginID("com.example.disabled"),
    name: "Disabled Plugin",
    summary: "Has no permissions or settings while disabled.",
    category: .developer,
    systemImage: "gear",
    isEnabledByDefault: false
  )

  func start(context: PluginContext) throws {}
  func stop() {}
}

@MainActor
private final class RecordingSettingsHost: PluginHost {
  let onOpen: @MainActor (PluginID, String?) -> Void

  init(onOpen: @escaping @MainActor (PluginID, String?) -> Void) {
    self.onOpen = onOpen
  }

  func publish(_ activity: LiveActivity, from plugin: PluginID) {}
  func endActivity(key: String, from plugin: PluginID) {}
  func setCommands(_ commands: [PluginCommand], from plugin: PluginID) {}
  func openPluginSettings(for plugin: PluginID, reason: String?) { onOpen(plugin, reason) }
}
