#if os(macOS)
  import Carbon.HIToolbox
  import Foundation
  import MacInputPanelCore

  /// Opt-in global shortcut registrar for `⌥ Space` using `CarbonHotkeyBridge` (signature `"NHVC"`).
  @MainActor
  final class CarbonHotkeyRegistrar: VoiceHotkeyRegistrar {
    private static let hotKeySignature: OSType = 0x4E48_5643  // "NHVC"

    private let bridge = CarbonHotkeyBridge(signature: hotKeySignature, id: 1)

    func register(onTrigger: @escaping @MainActor @Sendable () -> Void) -> Bool {
      bridge.register(
        keyCode: UInt32(kVK_Space),
        carbonModifiers: UInt32(optionKey),
        onTrigger: onTrigger
      ) == noErr
    }

    func unregister() {
      bridge.unregister()
    }
  }
#endif
