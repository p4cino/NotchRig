import NotchPluginSDK

/// Tracks which category sections, external section, and plugin rows are expanded in
/// *Settings › Plugins*.
struct PluginSettingsExpansionState: Hashable, Sendable {
  var expandedCategories: Set<PluginCategory> = []
  var isExternalExpanded = false
  var hasExplicitlyToggledExternal = false
  var expandedPlugins: Set<PluginID> = []

  func isCategoryExpanded(_ category: PluginCategory, isSearching: Bool) -> Bool {
    isSearching || expandedCategories.contains(category)
  }

  mutating func toggleCategory(_ category: PluginCategory) {
    if !expandedCategories.insert(category).inserted {
      expandedCategories.remove(category)
    }
  }

  func isExternalSectionExpanded(isSearching: Bool, hasExternalContent: Bool) -> Bool {
    if isSearching { return true }
    return hasExplicitlyToggledExternal ? isExternalExpanded : hasExternalContent
  }

  mutating func toggleExternal(hasExternalContent: Bool) {
    isExternalExpanded = !isExternalSectionExpanded(
      isSearching: false, hasExternalContent: hasExternalContent)
    hasExplicitlyToggledExternal = true
  }

  func isPluginExpanded(_ id: PluginID, hasError: Bool) -> Bool {
    hasError || expandedPlugins.contains(id)
  }

  mutating func setPluginExpanded(_ expanded: Bool, for id: PluginID) {
    if expanded {
      expandedPlugins.insert(id)
    } else {
      expandedPlugins.remove(id)
    }
  }

  mutating func revealPlugin(_ id: PluginID, in category: PluginCategory) {
    expandedCategories.insert(category)
    expandedPlugins.insert(id)
  }

  mutating func revealExternalPlugin() {
    isExternalExpanded = true
    hasExplicitlyToggledExternal = true
  }

  func hasAnyExpanded(categories: [PluginCategory], hasExternalContent: Bool) -> Bool {
    !expandedCategories.isEmpty
      || !expandedPlugins.isEmpty
      || isExternalSectionExpanded(isSearching: false, hasExternalContent: hasExternalContent)
  }

  mutating func expandAll(categories: [PluginCategory]) {
    expandedCategories = Set(categories)
    isExternalExpanded = true
    hasExplicitlyToggledExternal = true
  }

  mutating func collapseAll() {
    expandedCategories.removeAll()
    expandedPlugins.removeAll()
    isExternalExpanded = false
    hasExplicitlyToggledExternal = true
  }
}
