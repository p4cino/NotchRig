import Foundation
import Testing

@testable import PluginLauncher

struct SystemSettingsCatalogTests {
  @Test func allCatalogEntriesHaveUniqueValidSystemPreferencesURLs() {
    let panes = SystemSettingsCatalog.panes
    #expect(!panes.isEmpty)
    #expect(Set(panes.map(\.id)).count == panes.count)
    #expect(Set(panes.map(\.urlString)).count == panes.count)

    for pane in panes {
      #expect(pane.url != nil, "Invalid URL for pane \(pane.id): \(pane.urlString)")
      #expect(SystemSettingsCatalog.isKnownPaneURL(pane.urlString))
      #expect(pane.url?.scheme?.lowercased() == SystemSettingsCatalog.scheme)
    }
  }

  @Test func rejectsMalformedOrUnexpectedURLs() {
    let invalid = [
      "",
      "https://example.com",
      "file:///System/Applications/Calculator.app",
      "javascript:alert(1)",
      "x-apple.systempreferences:",
      "x-apple.systempreferences://evil.example/com.apple.BluetoothSettings",
      "x-apple.systempreferences:../etc/passwd",
      "x-apple.systempreferences:com.apple.BluetoothSettings/extra",
      "x-apple.systempreferences:com.apple.BluetoothSettings#frag",
      "x-apple.systempreferences:com.apple.BluetoothSettings?bad query",
      "x-apple.systempreferences:com.apple.BluetoothSettings\n",
      "x-apple.systempreferences:com.example.unknown-pane",
    ]
    for candidate in invalid {
      #expect(!SystemSettingsCatalog.isKnownPaneURL(candidate), "Should reject: \(candidate)")
    }
    #expect(SystemSettingsCatalog.validatedURL(from: "x-apple.systempreferences://host/id") == nil)
    #expect(SystemSettingsCatalog.validatedURL(from: "x-apple.systempreferences:a..b") == nil)
    #expect(
      SystemSettingsCatalog.validatedURL(
        from: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") != nil
    )
  }
}
