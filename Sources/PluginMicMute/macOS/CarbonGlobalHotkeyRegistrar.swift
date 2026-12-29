#if os(macOS)
  import Carbon.HIToolbox
  import Foundation
  import MacInputPanelCore
  import NotchPluginSDK

  /// Opt-in global shortcut registrar backed by `CarbonHotkeyBridge`.
  ///
  /// Uses signature `"NHMM"` (`0x4E48_4D4D`), distinct from Command Palette (`"NHCP"`), Voice
  /// Capture (`"NHVC"`), and Launcher (`"NHLN"`). Requires no Accessibility permission.
  @MainActor
  final class CarbonGlobalHotkeyRegistrar: GlobalHotkeyRegistrar {
    private static let hotKeySignature: OSType = 0x4E48_4D4D  // "NHMM"

    private let bridge = CarbonHotkeyBridge(signature: hotKeySignature, id: 1)

    var isAvailable: Bool { true }

    func register(
      _ shortcut: GlobalShortcut,
      onTrigger: @escaping @MainActor @Sendable () -> Void
    ) -> Result<Void, GlobalHotkeyError> {
      guard shortcut.isValid else { return .failure(.invalidShortcut) }
      let modifiers = CarbonHotkeyBridge.carbonModifiers(
        command: shortcut.modifiers.contains(.command),
        option: shortcut.modifiers.contains(.option),
        control: shortcut.modifiers.contains(.control),
        shift: shortcut.modifiers.contains(.shift)
      )
      switch bridge.registerResult(
        keyCode: shortcut.keyCode,
        carbonModifiers: modifiers,
        onTrigger: onTrigger
      ) {
      case .success:
        return .success(())
      case .failure(.handlerInstallFailed):
        return .failure(.unavailable)
      case .failure(.conflict(let status)):
        return .failure(.conflict(osStatus: status))
      }
    }

    func unregister() {
      bridge.unregister()
    }
  }
#endif
