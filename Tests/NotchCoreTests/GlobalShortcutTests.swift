import Foundation
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import NotchCore

@MainActor
struct GlobalShortcutTests {
  @Test func validatesSupportedShortcutsAndRejectsInvalidOnes() {
    let validCombos = [
      GlobalShortcut.recommendedCommandPalette,
      GlobalShortcut(keyCode: GlobalShortcutKey.space, modifiers: [.command]),
      GlobalShortcut(keyCode: GlobalShortcutKey.k, modifiers: [.control, .option]),
      GlobalShortcut(keyCode: GlobalShortcutKey.f5, modifiers: [.command]),
      GlobalShortcut(keyCode: GlobalShortcutKey.upArrow, modifiers: [.control, .shift]),
      GlobalShortcut(keyCode: GlobalShortcutKey.forwardDelete, modifiers: [.option]),
    ]
    for shortcut in validCombos {
      #expect(shortcut.validationError == nil)
      #expect(shortcut.isValid)
    }

    // Bare keys and Shift-only combinations are rejected.
    #expect(
      GlobalShortcut(keyCode: GlobalShortcutKey.space, modifiers: []).validationError
        == .missingPrimaryModifier
    )
    #expect(
      GlobalShortcut(keyCode: GlobalShortcutKey.k, modifiers: []).validationError
        == .missingPrimaryModifier
    )
    #expect(
      GlobalShortcut(keyCode: GlobalShortcutKey.k, modifiers: [.shift]).validationError
        == .missingPrimaryModifier
    )
    #expect(
      GlobalShortcut(keyCode: GlobalShortcutKey.space, modifiers: [.shift]).validationError
        == .missingPrimaryModifier
    )

    // Modifier key codes (54...63) are rejected.
    for keyCode in UInt32(54)...UInt32(63) {
      #expect(
        GlobalShortcut(keyCode: keyCode, modifiers: [.command]).validationError
          == .unsupportedKeyCode
      )
      #expect(!GlobalShortcut(keyCode: keyCode, modifiers: [.command]).isValid)
    }

    // Out-of-range key codes are rejected.
    #expect(
      GlobalShortcut(keyCode: GlobalShortcutKey.maxValidKeyCode + 1, modifiers: [.command])
        .validationError == .unsupportedKeyCode
    )
    #expect(
      GlobalShortcut(keyCode: 999, modifiers: [.option, .shift]).validationError
        == .unsupportedKeyCode
    )

    // In-range but unsupported key codes (e.g. ISO section, keypad decimal, media mute, help).
    for keyCode: UInt32 in [10, 65, 74, 110, 114] {
      #expect(
        GlobalShortcut(keyCode: keyCode, modifiers: [.command]).validationError
          == .unsupportedKeyCode
      )
    }

    // Unknown high modifier bits alone do not count as a primary modifier.
    #expect(
      GlobalShortcut(
        keyCode: GlobalShortcutKey.space,
        modifiers: GlobalShortcut.Modifiers(rawValue: 0x10)
      ).validationError == .missingPrimaryModifier
    )

    // Reserved single-Command macOS shortcuts are rejected, including with extra unknown bits.
    for keyCode in [
      GlobalShortcutKey.q, GlobalShortcutKey.w, GlobalShortcutKey.h, GlobalShortcutKey.m,
    ] {
      #expect(
        GlobalShortcut(keyCode: keyCode, modifiers: [.command]).validationError
          == .reservedSystemShortcut
      )
      #expect(
        GlobalShortcut(
          keyCode: keyCode,
          modifiers: GlobalShortcut.Modifiers(rawValue: 0x11)
        ).validationError == .reservedSystemShortcut
      )
    }

    // Additional modifiers make those keys valid non-reserved shortcuts.
    #expect(
      GlobalShortcut(keyCode: GlobalShortcutKey.q, modifiers: [.option, .command]).isValid
    )
    #expect(
      GlobalShortcut(keyCode: GlobalShortcutKey.w, modifiers: [.control, .command]).isValid
    )
    #expect(
      GlobalShortcut(keyCode: GlobalShortcutKey.h, modifiers: [.shift, .command]).isValid
    )
  }

  @Test func formatsDisplayAndAccessibilityStringsInCanonicalOrder() {
    let recommended = GlobalShortcut.recommendedCommandPalette
    #expect(recommended.displayString == "⌥⇧Space")
    #expect(recommended.accessibilityDescription == "Option Shift Space")

    let allMods = GlobalShortcut(
      keyCode: GlobalShortcutKey.k,
      modifiers: [.command, .shift, .option, .control]
    )
    #expect(allMods.displayString == "⌃⌥⇧⌘K")
    #expect(allMods.accessibilityDescription == "Control Option Shift Command K")

    let digit = GlobalShortcut(keyCode: GlobalShortcutKey.digit7, modifiers: [.command])
    #expect(digit.displayString == "⌘7")
    #expect(digit.accessibilityDescription == "Command 7")

    let functionKey = GlobalShortcut(keyCode: GlobalShortcutKey.f12, modifiers: [.control, .shift])
    #expect(functionKey.displayString == "⌃⇧F12")
    #expect(functionKey.accessibilityDescription == "Control Shift F12")

    let special = GlobalShortcut(keyCode: GlobalShortcutKey.returnKey, modifiers: [.option])
    #expect(special.displayString == "⌥↩")
    #expect(special.accessibilityDescription == "Option Return")
  }

  @Test func codableRoundTripAndModifierBitMasking() throws {
    let original = GlobalShortcut(
      keyCode: GlobalShortcutKey.p,
      modifiers: [.command, .shift]
    )
    let encoded = try JSONEncoder().encode(original)
    let decoded = try JSONDecoder().decode(GlobalShortcut.self, from: encoded)
    #expect(decoded == original)

    // Unknown high bits are masked to the lower 4 modifier bits during decoding.
    let rawWithExtraBits = Data(#"{"keyCode": 49, "modifiers": 255}"#.utf8)
    let masked = try JSONDecoder().decode(GlobalShortcut.self, from: rawWithExtraBits)
    #expect(masked.modifiers == [.command, .option, .control, .shift])
    #expect(masked.modifiers.rawValue == 0xF)

    // Re-encoding strips high bits even when constructed directly with an unmasked raw value.
    let unmasked = GlobalShortcut(
      keyCode: GlobalShortcutKey.space,
      modifiers: GlobalShortcut.Modifiers(rawValue: 0xF2)
    )
    let reencoded = try JSONEncoder().encode(unmasked)
    let roundTripped = try JSONDecoder().decode(GlobalShortcut.self, from: reencoded)
    #expect(roundTripped.modifiers == [.option])
    #expect(roundTripped.modifiers.rawValue == 0x2)
  }

  @Test func settingsBackwardsCompatibilityAndCorruptShortcutSanitization() {
    let store = InMemoryStore()
    func load(_ json: String) -> NotchSettings {
      store.setData(Data(json.utf8), forKey: NotchSettings.storageKey)
      return NotchSettings(store: store)
    }

    // Legacy JSON without commandPaletteShortcut decodes to nil.
    let legacy = load(#"{"theme": "classicBlack", "visibleActivityLimit": 2}"#)
    #expect(legacy.values.commandPaletteShortcut == nil)

    // Corrupt modifier array decodes safely to nil while preserving other fields.
    let arrayMods = load(
      #"{"theme": "classicBlack", "commandPaletteShortcut": {"keyCode": 49, "modifiers": []}}"#
    )
    #expect(arrayMods.values.theme == .classicBlack)
    #expect(arrayMods.values.commandPaletteShortcut == nil)

    // Zero modifiers and modifier keyCodes are sanitized to nil.
    let zeroMods = load(
      #"{"commandPaletteShortcut": {"keyCode": 49, "modifiers": 0}}"#
    )
    #expect(zeroMods.values.commandPaletteShortcut == nil)

    let modifierKey = load(
      #"{"commandPaletteShortcut": {"keyCode": 55, "modifiers": 1}}"#
    )
    #expect(modifierKey.values.commandPaletteShortcut == nil)

    // Explicit null and non-object values fall back to nil while preserving other fields.
    let explicitNull = load(
      #"{"theme": "classicBlack", "commandPaletteShortcut": null}"#
    )
    #expect(explicitNull.values.theme == .classicBlack)
    #expect(explicitNull.values.commandPaletteShortcut == nil)

    let nonObject = load(
      #"{"theme": "classicBlack", "commandPaletteShortcut": "option+shift+space"}"#
    )
    #expect(nonObject.values.theme == .classicBlack)
    #expect(nonObject.values.commandPaletteShortcut == nil)

    let reserved = load(
      #"{"commandPaletteShortcut": {"keyCode": 12, "modifiers": 1}}"#
    )
    #expect(reserved.values.commandPaletteShortcut == nil)

    // Direct invalid assignment sanitizes to nil.
    let direct = NotchSettings(store: InMemoryStore())
    direct.values.commandPaletteShortcut = GlobalShortcut(
      keyCode: GlobalShortcutKey.space, modifiers: [.shift]
    )
    #expect(direct.values.commandPaletteShortcut == nil)
  }

  @Test func unavailableRegistrarReportsUnavailableAndNeverRegisters() {
    let settings = NotchSettings(store: InMemoryStore())
    let unavailable = UnavailableGlobalHotkeyRegistrar()
    let controller = GlobalShortcutController(settings: settings, registrar: unavailable)

    #expect(!controller.isAvailable)
    #expect(controller.status == .unavailable)
    controller.setShortcut(.recommendedCommandPalette)
    #expect(controller.status == .unavailable)
    #expect(controller.shortcut == .recommendedCommandPalette)

    // Also test a fake unavailable registrar to assert zero register calls.
    let fake = FakeGlobalHotkeyRegistrar(isAvailable: false)
    let fakeController = GlobalShortcutController(
      settings: NotchSettings(store: InMemoryStore()), registrar: fake
    )
    fakeController.reconcile()
    fakeController.setShortcut(.recommendedCommandPalette)
    #expect(fakeController.status == .unavailable)
    #expect(fake.registerCalls.isEmpty)
  }

  @Test func controllerLifecyclePersistenceIdempotencyAndInvalidRejection() {
    let store = InMemoryStore()
    let settings = NotchSettings(store: store)
    let registrar = FakeGlobalHotkeyRegistrar()
    let controller = GlobalShortcutController(settings: settings, registrar: registrar)

    var triggers = 0
    controller.setTriggerHandler { triggers += 1 }
    controller.reconcile()

    #expect(controller.isAvailable)
    #expect(controller.status == .disabled)
    #expect(controller.shortcut == nil)
    #expect(registrar.registerCalls.isEmpty)

    // Invalid shortcut is ignored without persisting or registering.
    controller.setShortcut(GlobalShortcut(keyCode: GlobalShortcutKey.k, modifiers: []))
    #expect(controller.shortcut == nil)
    #expect(controller.status == .disabled)
    #expect(registrar.registerCalls.isEmpty)
    #expect(store.storage.isEmpty)

    // Valid shortcut persists and registers.
    let recommended = GlobalShortcut.recommendedCommandPalette
    controller.setShortcut(recommended)
    #expect(controller.shortcut == recommended)
    #expect(controller.status == .registered(recommended))
    #expect(registrar.registerCalls == [recommended])
    #expect(registrar.unregisterCount == 0)
    #expect(NotchSettings(store: store).values.commandPaletteShortcut == recommended)

    // Redundant reconcile does not unregister or re-register.
    controller.reconcile()
    #expect(registrar.registerCalls == [recommended])
    #expect(registrar.unregisterCount == 0)

    // Trigger invokes handler while active.
    registrar.simulateTrigger()
    #expect(triggers == 1)

    // Invalid or reserved shortcut rejected without clobbering existing valid shortcut.
    controller.setShortcut(GlobalShortcut(keyCode: GlobalShortcutKey.q, modifiers: [.command]))
    #expect(controller.shortcut == recommended)
    #expect(controller.status == .registered(recommended))
    #expect(registrar.registerCalls == [recommended])
    #expect(registrar.unregisterCount == 0)
    #expect(NotchSettings(store: store).values.commandPaletteShortcut == recommended)

    // Replacing the trigger handler while registered routes to the new handler without re-registering.
    var replacementTriggers = 0
    controller.setTriggerHandler { replacementTriggers += 1 }
    #expect(registrar.registerCalls == [recommended])
    #expect(registrar.unregisterCount == 0)
    registrar.simulateTrigger()
    #expect(triggers == 1)
    #expect(replacementTriggers == 1)

    // Recording suspends registration and drops any late trigger callback.
    controller.setRecording(true)
    #expect(controller.status == .suspended(recommended))
    #expect(registrar.unregisterCount == 1)
    registrar.simulateTrigger()
    #expect(triggers == 1)
    #expect(replacementTriggers == 1)

    // Updating shortcut while recording persists without double-registering the old shortcut.
    let alternate = GlobalShortcut(keyCode: GlobalShortcutKey.k, modifiers: [.control, .option])
    controller.setShortcut(alternate)
    #expect(controller.shortcut == alternate)
    #expect(controller.status == .suspended(alternate))
    #expect(registrar.registerCalls == [recommended])

    controller.setRecording(false)
    #expect(controller.status == .registered(alternate))
    #expect(registrar.registerCalls == [recommended, alternate])

    // Clearing via setShortcut(nil) unregisters, persists nil, and sets disabled.
    controller.setShortcut(nil)
    #expect(controller.shortcut == nil)
    #expect(controller.status == .disabled)
    #expect(registrar.unregisterCount == 2)
    #expect(NotchSettings(store: store).values.commandPaletteShortcut == nil)

    // External mutation + reconcile keeps state in sync.
    settings.values.commandPaletteShortcut = recommended
    controller.reconcile()
    #expect(controller.status == .registered(recommended))
    settings.values.commandPaletteShortcut = nil
    controller.reconcile()
    #expect(controller.status == .disabled)
    #expect(registrar.unregisterCount == 3)

    // Recording when disabled remains disabled.
    controller.setRecording(true)
    #expect(controller.status == .disabled)
    controller.setRecording(false)
    #expect(controller.status == .disabled)
  }

  @Test func controllerHandlesConflictAndRetry() {
    let settings = NotchSettings(store: InMemoryStore())
    let registrar = FakeGlobalHotkeyRegistrar()
    let controller = GlobalShortcutController(settings: settings, registrar: registrar)

    let first = GlobalShortcut.recommendedCommandPalette
    let second = GlobalShortcut(keyCode: GlobalShortcutKey.p, modifiers: [.command, .shift])

    controller.setShortcut(first)
    #expect(controller.status == .registered(first))

    // Switching to a conflicting shortcut unregisters the previous one and surfaces conflict.
    registrar.nextResult = .failure(.conflict(osStatus: -9878))
    controller.setShortcut(second)
    #expect(registrar.unregisterCount == 1)
    #expect(controller.status == .conflict(second, osStatus: -9878))

    // Retrying via reconcile once conflict clears succeeds.
    registrar.nextResult = .success(())
    controller.reconcile()
    #expect(controller.status == .registered(second))
    #expect(registrar.registerCalls == [first, second, second])
  }

  @Test func shutDownUnregistersSynchronouslyAndDropsLateTriggers() {
    let settings = NotchSettings(store: InMemoryStore())
    let registrar = FakeGlobalHotkeyRegistrar()
    let controller = GlobalShortcutController(settings: settings, registrar: registrar)

    var triggers = 0
    controller.setTriggerHandler { triggers += 1 }
    controller.setShortcut(.recommendedCommandPalette)
    #expect(controller.status == .registered(.recommendedCommandPalette))

    let staleCallback = registrar.lastCallback
    controller.shutDown()
    #expect(registrar.unregisterCount == 1)
    #expect(controller.status == .disabled)

    staleCallback?()
    #expect(triggers == 0)

    let alternate = GlobalShortcut(keyCode: GlobalShortcutKey.k, modifiers: [.control, .option])
    controller.setShortcut(alternate)
    #expect(settings.values.commandPaletteShortcut == .recommendedCommandPalette)
    #expect(controller.status == .disabled)
    #expect(registrar.registerCalls.count == 1)

    controller.setRecording(true)
    #expect(controller.status == .disabled)
    controller.setRecording(false)
    #expect(controller.status == .disabled)
    #expect(registrar.registerCalls.count == 1)

    controller.reconcile()
    #expect(registrar.registerCalls.count == 1)
  }

  @Test func hostToggleCommandPaletteTransitions() {
    let host = NotchHostModel()
    #expect(host.mode == .compact)

    host.toggleCommandPalette()
    #expect(host.mode == .commandPalette)

    host.toggleCommandPalette()
    #expect(host.mode == .compact)

    host.expand()
    #expect(host.mode == .expanded)

    host.toggleCommandPalette()
    #expect(host.mode == .commandPalette)

    host.toggleCommandPalette()
    #expect(host.mode == .compact)
  }
}

@MainActor
private final class FakeGlobalHotkeyRegistrar: GlobalHotkeyRegistrar {
  let isAvailable: Bool
  var nextResult: Result<Void, GlobalHotkeyError> = .success(())
  var registerCalls: [GlobalShortcut] = []
  var unregisterCount = 0
  var lastCallback: (@MainActor @Sendable () -> Void)?

  init(isAvailable: Bool = true) {
    self.isAvailable = isAvailable
  }

  func register(
    _ shortcut: GlobalShortcut,
    onTrigger: @escaping @MainActor @Sendable () -> Void
  ) -> Result<Void, GlobalHotkeyError> {
    registerCalls.append(shortcut)
    switch nextResult {
    case .success:
      lastCallback = onTrigger
      return .success(())
    case .failure(let error):
      lastCallback = nil
      return .failure(error)
    }
  }

  func unregister() {
    unregisterCount += 1
    lastCallback = nil
  }

  func simulateTrigger() {
    lastCallback?()
  }
}
