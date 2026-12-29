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
    private func findTabView(in view: NSView) -> NSTabView? {
      if let tabView = view as? NSTabView { return tabView }
      for subview in view.subviews {
        if let found = findTabView(in: subview) { return found }
      }
      return nil
    }
  #endif
}
