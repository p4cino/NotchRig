import Foundation
import NotchCore
import NotchPluginSDK
import Testing

@testable import PluginMicMute

/// Test double for `MicMuteHotkeyRegistrar` recording calls and retaining triggers to replay late
/// callbacks after `unregister()` or `stop()`.
@MainActor
final class MockMicMuteHotkeyRegistrar: MicMuteHotkeyRegistrar {
  var isAvailable: Bool
  var registerResult: Result<Void, MicMuteHotkeyError> = .success(())
  private(set) var registerCalls: [MicMuteShortcut] = []
  private(set) var unregisterCalls = 0
  private(set) var lastTrigger: (@MainActor @Sendable () -> Void)?
  private(set) var isRegistered = false

  init(isAvailable: Bool = true) {
    self.isAvailable = isAvailable
  }

  func register(
    _ shortcut: MicMuteShortcut,
    onTrigger: @escaping @MainActor @Sendable () -> Void
  ) -> Result<Void, MicMuteHotkeyError> {
    registerCalls.append(shortcut)
    lastTrigger = onTrigger
    switch registerResult {
    case .success:
      isRegistered = true
    case .failure:
      isRegistered = false
    }
    return registerResult
  }

  func unregister() {
    unregisterCalls += 1
    isRegistered = false
  }

  func simulateTrigger() {
    lastTrigger?()
  }
}

struct MicMuteShortcutTests {
  // MARK: Validation and formatting

  @Test func recommendedShortcutIsOptionShiftMAndValid() {
    let shortcut = MicMuteShortcut.recommended
    #expect(shortcut.keyCode == 46)
    #expect(shortcut.keyCode == MicMuteShortcutKey.m)
    #expect(shortcut.modifiers == [.option, .shift])
    #expect(shortcut.isValid)
    #expect(shortcut.validationError == nil)
    #expect(shortcut.displayString == "⌥⇧M")
    #expect(shortcut.accessibilityDescription == "Option Shift M")
  }

  @Test func displayStringAndAccessibilityOrderModifiersCanonically() {
    let all = MicMuteShortcut(
      keyCode: MicMuteShortcutKey.space,
      modifiers: [.command, .shift, .option, .control]
    )
    #expect(all.displayString == "⌃⌥⇧⌘Space")
    #expect(all.accessibilityDescription == "Control Option Shift Command Space")

    let arrows = MicMuteShortcut(
      keyCode: MicMuteShortcutKey.leftArrow,
      modifiers: [.control, .command]
    )
    #expect(arrows.displayString == "⌃⌘←")
    #expect(arrows.accessibilityDescription == "Control Command Left Arrow")
  }

  @Test func bareKeysShiftOnlyAndUnknownBitsAreRejected() {
    #expect(
      MicMuteShortcut(keyCode: MicMuteShortcutKey.m, modifiers: []).validationError
        == .missingPrimaryModifier
    )
    #expect(
      MicMuteShortcut(keyCode: MicMuteShortcutKey.m, modifiers: [.shift]).validationError
        == .missingPrimaryModifier
    )
    #expect(
      MicMuteShortcut(
        keyCode: MicMuteShortcutKey.m,
        modifiers: MicMuteShortcut.Modifiers(rawValue: 0xF0)
      ).validationError == .missingPrimaryModifier
    )
  }

  @Test func modifierOutOfRangeAndUnmappedKeyCodesAreRejected() {
    for modifierKey: UInt32 in 54...63 {
      let shortcut = MicMuteShortcut(keyCode: modifierKey, modifiers: [.option])
      #expect(shortcut.validationError == .unsupportedKeyCode)
      #expect(!shortcut.isValid)
    }

    let unsupported: [UInt32] = [10, 52, 65, 127, 999, UInt32.max]
    for keyCode in unsupported {
      let shortcut = MicMuteShortcut(keyCode: keyCode, modifiers: [.command])
      #expect(shortcut.validationError == .unsupportedKeyCode)
      #expect(!shortcut.isValid)
    }
  }

  @Test func reservedSingleCommandChordsAreRejectedUnlessPairedWithAnotherModifier() {
    let reserved: [UInt32] = [
      MicMuteShortcutKey.q,
      MicMuteShortcutKey.w,
      MicMuteShortcutKey.h,
      MicMuteShortcutKey.m,
    ]
    for keyCode in reserved {
      #expect(
        MicMuteShortcut(keyCode: keyCode, modifiers: [.command]).validationError
          == .reservedSystemShortcut
      )
      // Unknown upper bits must not bypass the reserved single-Command check.
      #expect(
        MicMuteShortcut(
          keyCode: keyCode,
          modifiers: MicMuteShortcut.Modifiers(rawValue: 0x11)
        ).validationError == .reservedSystemShortcut
      )
      #expect(MicMuteShortcut(keyCode: keyCode, modifiers: [.command, .shift]).isValid)
      #expect(MicMuteShortcut(keyCode: keyCode, modifiers: [.command, .option]).isValid)
      #expect(MicMuteShortcut(keyCode: keyCode, modifiers: [.command, .control]).isValid)
    }
  }

  @Test func codableRoundTripsAndMasksUnknownModifierBits() throws {
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()

    let dirty = MicMuteShortcut(
      keyCode: MicMuteShortcutKey.m,
      modifiers: MicMuteShortcut.Modifiers(rawValue: 0xFF)
    )
    let encoded = try encoder.encode(dirty)
    let json = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
    #expect(json?["keyCode"] as? Int == Int(MicMuteShortcutKey.m))
    #expect(json?["modifiers"] as? Int == 0x0F)

    let decodedDirty = try decoder.decode(
      MicMuteShortcut.self,
      from: Data(#"{"keyCode":46,"modifiers":255}"#.utf8)
    )
    #expect(decodedDirty.modifiers.rawValue == 0x0F)
    #expect(decodedDirty.displayString == "⌃⌥⇧⌘M")

    let roundTripped = try decoder.decode(
      MicMuteShortcut.self,
      from: encoder.encode(MicMuteShortcut.recommended)
    )
    #expect(roundTripped == .recommended)
  }

  @MainActor
  @Test func unavailableDefaultRegistrarReportsUnavailable() {
    let registrar = UnavailableMicMuteHotkeyRegistrar()
    #expect(!registrar.isAvailable)
    let result = registrar.register(.recommended, onTrigger: {})
    if case .failure(.unavailable) = result {
      // expected
    } else {
      Issue.record("Expected .failure(.unavailable), got \(result)")
    }
    registrar.unregister()
  }
}

@MainActor
struct MicMuteHotkeyLifecycleTests {
  private let id = MicMutePlugin.manifest.id
  private let preferenceKey =
    "plugin.\(MicMutePlugin.manifest.id).\(MicMuteModel.shortcutPreferenceKey)"

  private func makeHub(
    state: MicrophoneState = .live,
    registrar: MockMicMuteHotkeyRegistrar = MockMicMuteHotkeyRegistrar(),
    store: InMemoryStore = InMemoryStore()
  ) throws -> (NotchHub, MockMicrophone, MockMicMuteHotkeyRegistrar, InMemoryStore) {
    let mic = MockMicrophone(state: state)
    let hub = NotchHub(store: store)
    try hub.plugins.register(MicMutePlugin.self) {
      MicMutePlugin(control: mic, makeHotkeyRegistrar: { registrar })
    }
    return (hub, mic, registrar, store)
  }

  private func activeModel(in hub: NotchHub) throws -> MicMuteModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? MicMutePlugin)
    return try #require(plugin.model)
  }

  // MARK: Default OFF and persistence sanitization

  @Test func defaultIsOffWithZeroRegistrationsAtStart() throws {
    let (hub, _, registrar, store) = try makeHub()
    let model = try activeModel(in: hub)

    #expect(model.shortcut == nil)
    #expect(model.status == .disabled)
    #expect(model.isHotkeyAvailable)
    #expect(registrar.registerCalls.isEmpty)
    #expect(registrar.unregisterCalls == 0)
    #expect(store.data(forKey: preferenceKey) == nil)
  }

  @Test func unavailableRegistrarSetsUnavailableStatusAndNeverRegisters() throws {
    let mic = MockMicrophone(state: .live)
    let hub = NotchHub(store: InMemoryStore())
    try hub.plugins.register(MicMutePlugin.self) { MicMutePlugin(control: mic) }

    let model = try activeModel(in: hub)
    #expect(!model.isHotkeyAvailable)
    #expect(model.status == .unavailable)

    model.setShortcut(.recommended)
    #expect(model.shortcut == .recommended)
    #expect(model.status == .unavailable)

    model.setShortcut(nil)
    #expect(model.shortcut == nil)
    #expect(model.status == .unavailable)
  }

  @Test func corruptJSONAndInvalidPersistedShortcutsSanitizeToNil() throws {
    let invalidPayloads: [Data] = [
      Data("{not valid json".utf8),
      Data("null".utf8),
      Data("[]".utf8),
      Data(#"{"keyCode":46}"#.utf8),
      Data(#"{"keyCode":46,"modifiers":"cmd"}"#.utf8),
      Data(#"{"keyCode":46,"modifiers":0}"#.utf8),
      Data(#"{"keyCode":46,"modifiers":8}"#.utf8),
      Data(#"{"keyCode":12,"modifiers":1}"#.utf8),
      Data(#"{"keyCode":55,"modifiers":2}"#.utf8),
      Data(#"{"keyCode":999,"modifiers":2}"#.utf8),
    ]

    for payload in invalidPayloads {
      let store = InMemoryStore()
      store.setData(payload, forKey: preferenceKey)
      let (hub, _, registrar, _) = try makeHub(store: store)
      let model = try activeModel(in: hub)

      #expect(model.shortcut == nil)
      #expect(model.status == .disabled)
      #expect(registrar.registerCalls.isEmpty)
      #expect(store.value(MicMuteShortcut.self, forKey: preferenceKey) == nil)
    }
  }

  @Test func validPersistedShortcutRegistersAtStartAndReEnabling() throws {
    let store = InMemoryStore()
    try store.setValue(MicMuteShortcut.recommended, forKey: preferenceKey)
    let (hub, mic, registrar, _) = try makeHub(store: store)

    let model = try activeModel(in: hub)
    #expect(model.shortcut == .recommended)
    #expect(model.status == .registered(.recommended))
    #expect(registrar.registerCalls == [.recommended])

    registrar.simulateTrigger()
    #expect(mic.setMutedCalls == [true])

    hub.plugins.setEnabled(false, for: id)
    #expect(registrar.unregisterCalls == 1)

    hub.plugins.setEnabled(true, for: id)
    let restarted = try activeModel(in: hub)
    #expect(restarted.shortcut == .recommended)
    #expect(restarted.status == .registered(.recommended))
    #expect(registrar.registerCalls == [.recommended, .recommended])
  }

  // MARK: Register, conflict, and reconcile idempotency

  @Test func setShortcutValidatesPersistsAndClears() throws {
    let (hub, _, registrar, store) = try makeHub()
    let model = try activeModel(in: hub)

    model.setShortcut(.recommended)
    #expect(model.shortcut == .recommended)
    #expect(model.status == .registered(.recommended))
    #expect(registrar.registerCalls == [.recommended])
    #expect(store.value(MicMuteShortcut.self, forKey: preferenceKey) == .recommended)

    // Invalid shortcuts must be ignored without altering persistence or active registration.
    model.setShortcut(MicMuteShortcut(keyCode: MicMuteShortcutKey.q, modifiers: [.command]))
    model.setShortcut(MicMuteShortcut(keyCode: MicMuteShortcutKey.m, modifiers: [.shift]))
    #expect(model.shortcut == .recommended)
    #expect(model.status == .registered(.recommended))
    #expect(registrar.registerCalls == [.recommended])
    #expect(registrar.unregisterCalls == 0)
    #expect(store.value(MicMuteShortcut.self, forKey: preferenceKey) == .recommended)

    model.setShortcut(nil)
    #expect(model.shortcut == nil)
    #expect(model.status == .disabled)
    #expect(!registrar.isRegistered)
    #expect(registrar.unregisterCalls == 1)
    #expect(store.value(MicMuteShortcut.self, forKey: preferenceKey) == nil)
  }

  @Test func reconcileIsIdempotentWhenRegisteredAndRetriesAfterConflict() throws {
    let (hub, _, registrar, _) = try makeHub()
    let model = try activeModel(in: hub)

    model.setShortcut(.recommended)
    model.reconcile()
    model.reconcile()
    #expect(registrar.registerCalls == [.recommended])
    #expect(registrar.unregisterCalls == 0)

    let alternate = MicMuteShortcut(keyCode: MicMuteShortcutKey.k, modifiers: [.control, .option])
    registrar.registerResult = .failure(.conflict(osStatus: -9868))
    model.setShortcut(alternate)

    // Previous active shortcut must be unregistered before attempting the conflicting one.
    #expect(registrar.unregisterCalls == 1)
    #expect(!registrar.isRegistered)
    #expect(model.status == .conflict(alternate, osStatus: -9868))

    registrar.registerResult = .success(())
    model.reconcile()
    #expect(registrar.registerCalls == [.recommended, alternate, alternate])
    #expect(model.status == .registered(alternate))
    #expect(registrar.isRegistered)
  }

  @Test func registrarFailureKindsMapToExpectedStatuses() throws {
    let (hub, _, registrar, _) = try makeHub()
    let model = try activeModel(in: hub)

    registrar.registerResult = .failure(.unavailable)
    model.setShortcut(.recommended)
    #expect(model.status == .unavailable)

    registrar.registerResult = .failure(.invalidShortcut)
    model.reconcile()
    #expect(model.status == .disabled)
  }

  // MARK: Recording suspend and resume

  @Test func recordingSuspendsActiveShortcutAndResumesCleanly() throws {
    let (hub, mic, registrar, _) = try makeHub()
    let model = try activeModel(in: hub)

    // Recording without a configured shortcut stays disabled.
    model.setRecording(true)
    #expect(model.status == .disabled)
    model.setRecording(false)
    #expect(model.status == .disabled)

    model.setShortcut(.recommended)
    #expect(model.status == .registered(.recommended))
    #expect(registrar.isRegistered)

    model.setRecording(true)
    model.setRecording(true)
    #expect(model.status == .suspended(.recommended))
    #expect(!registrar.isRegistered)
    #expect(registrar.unregisterCalls == 1)

    // Late trigger arriving while suspended must not toggle mute.
    registrar.simulateTrigger()
    #expect(mic.setMutedCalls.isEmpty)

    model.setRecording(false)
    model.setRecording(false)
    #expect(model.status == .registered(.recommended))
    #expect(registrar.isRegistered)
    #expect(registrar.registerCalls == [.recommended, .recommended])
  }

  // MARK: Trigger and shutdown guards

  @Test func triggerTogglesMuteOnlyWhileActiveAndDeviceAvailable() throws {
    let (hub, mic, registrar, _) = try makeHub()
    let model = try activeModel(in: hub)
    model.setShortcut(.recommended)

    registrar.simulateTrigger()
    #expect(model.state == .muted)
    #expect(mic.setMutedCalls == [true])

    registrar.simulateTrigger()
    #expect(model.state == .live)
    #expect(mic.setMutedCalls == [true, false])

    mic.simulateExternalChange(.unavailable)
    registrar.simulateTrigger()
    #expect(mic.setMutedCalls == [true, false])
  }

  @Test func stopUnregistersSynchronouslyAndDropsLateCallbacks() throws {
    let (hub, mic, registrar, _) = try makeHub()
    let model = try activeModel(in: hub)
    model.setShortcut(.recommended)
    let capturedTrigger = try #require(registrar.lastTrigger)

    hub.plugins.setEnabled(false, for: id)

    #expect(!registrar.isRegistered)
    #expect(registrar.unregisterCalls == 1)
    #expect(model.status == .disabled)

    // Late callbacks and post-stop calls must all be ignored.
    capturedTrigger()
    registrar.simulateTrigger()
    model.toggleMute()
    model.setShortcut(.recommended)
    model.setRecording(true)
    model.reconcile()
    model.shutDown()

    #expect(mic.setMutedCalls.isEmpty)
    #expect(registrar.registerCalls == [.recommended])
    #expect(registrar.unregisterCalls == 1)
  }
}
