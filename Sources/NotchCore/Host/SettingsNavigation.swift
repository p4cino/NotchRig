import Foundation
import NotchPluginSDK
import Observation

/// Tabs shown in the Settings window.
public enum SettingsTab: Hashable, Sendable {
  case general
  case plugins
  case updates
}

/// One-shot request to reveal and expand a specific plugin inside Settings › Plugins.
public struct PluginSettingsFocusRequest: Equatable, Sendable {
  public let id: UUID
  public let pluginID: PluginID

  public init(id: UUID = UUID(), pluginID: PluginID) {
    self.id = id
    self.pluginID = pluginID
  }
}

/// Highlight state for the plugin currently focused by a deep-link into Settings › Plugins.
public struct HighlightedPluginSettings: Equatable, Sendable {
  public let pluginID: PluginID
  public let reason: String?
  public let wasDisabledWhenFocused: Bool

  public init(
    pluginID: PluginID,
    reason: String? = nil,
    wasDisabledWhenFocused: Bool = false
  ) {
    self.pluginID = pluginID
    self.reason = reason
    self.wasDisabledWhenFocused = wasDisabledWhenFocused
  }
}

/// Shared navigation state driving tab selection and deep-linking into Settings › Plugins.
@Observable
@MainActor
public final class SettingsNavigation {
  private static let maxReasonLength = 400

  public var selectedTab: SettingsTab = .general
  public private(set) var pendingPluginFocus: PluginSettingsFocusRequest?
  public private(set) var highlightedPlugin: HighlightedPluginSettings?
  @ObservationIgnored public var onDismiss: (@MainActor () -> Void)?

  public init() {}

  public func focusPlugin(
    _ pluginID: PluginID,
    reason: String? = nil,
    isCurrentlyEnabled: Bool = true
  ) {
    let displayReason = Self.sanitizedReason(reason)
    selectedTab = .plugins
    pendingPluginFocus = PluginSettingsFocusRequest(pluginID: pluginID)
    highlightedPlugin = HighlightedPluginSettings(
      pluginID: pluginID,
      reason: displayReason,
      wasDisabledWhenFocused: !isCurrentlyEnabled
    )
  }

  public func consumePluginFocus(_ requestID: UUID) {
    guard pendingPluginFocus?.id == requestID else { return }
    pendingPluginFocus = nil
  }

  public func pluginDidEnable(_ pluginID: PluginID) {
    guard let highlightedPlugin,
      highlightedPlugin.pluginID == pluginID,
      highlightedPlugin.wasDisabledWhenFocused
    else { return }
    self.highlightedPlugin = nil
  }

  public func clearHighlight() {
    highlightedPlugin = nil
  }

  public func dismiss() {
    highlightedPlugin = nil
    pendingPluginFocus = nil
    onDismiss?()
  }

  private static func sanitizedReason(_ reason: String?) -> String? {
    guard let reason else { return nil }
    let cleaned = reason.unicodeScalars.filter { scalar in
      !CharacterSet.controlCharacters.contains(scalar)
        && !scalar.properties.isBidiControl
        && scalar.properties.generalCategory != .format
        && scalar.properties.generalCategory != .lineSeparator
        && scalar.properties.generalCategory != .paragraphSeparator
    }
    let trimmed = String(String.UnicodeScalarView(cleaned))
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    return trimmed.count > maxReasonLength
      ? String(trimmed.prefix(maxReasonLength))
      : trimmed
  }
}
