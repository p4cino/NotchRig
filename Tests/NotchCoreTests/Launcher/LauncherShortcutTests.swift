import Foundation
import Testing

@testable import PluginLauncher

struct LauncherShortcutTests {
  @Test func defaultShortcutIsValidAndDistinctDisplay() {
    let shortcut = LauncherShortcut.defaultShortcut
    #expect(shortcut.isValid)
    #expect(shortcut.validationError == nil)
    #expect(shortcut.displayString == "⌥⇧L")
  }

  @Test func rejectsMissingPrimaryUnsupportedAndReservedShortcuts() {
    #expect(
      LauncherShortcut(keyCode: LauncherShortcut.keyCodeL, modifiers: [.shift]).validationError
        == .missingPrimaryModifier
    )
    #expect(
      LauncherShortcut(keyCode: 55, modifiers: [.option]).validationError == .unsupportedKeyCode
    )
    #expect(
      LauncherShortcut(keyCode: 12, modifiers: [.command]).validationError
        == .reservedSystemShortcut
    )
    #expect(
      LauncherShortcut(keyCode: 12, modifiers: [.command, .shift]).isValid
    )
  }

  @Test func roundTripsCodable() throws {
    let original = LauncherShortcut.defaultShortcut
    let data = try JSONEncoder().encode(original)
    let decoded = try JSONDecoder().decode(LauncherShortcut.self, from: data)
    #expect(decoded == original)
  }
}
