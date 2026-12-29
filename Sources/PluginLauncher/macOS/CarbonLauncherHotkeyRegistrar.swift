#if os(macOS)
  import Carbon.HIToolbox
  import Foundation
  import MacInputPanelCore

  /// Opt-in global shortcut registrar backed by `CarbonHotkeyBridge`.
  ///
  /// Uses signature `"NHLN"` (`0x4E48_4C4E`), distinct from Command Palette (`"NHCP"`), Mic Mute
  /// (`"NHMM"`), and Voice Capture (`"NHVC"`). Requires no Accessibility permission.
  @MainActor
  final class CarbonLauncherHotkeyRegistrar: LauncherHotkeyRegistrar {
    private static let hotKeySignature: OSType = 0x4E48_4C4E  // "NHLN"

    private let bridge = CarbonHotkeyBridge(signature: hotKeySignature, id: 1)

    var isAvailable: Bool { true }

    func register(
      _ shortcut: LauncherShortcut,
      onTrigger: @escaping @MainActor @Sendable () -> Void
    ) -> Result<Void, LauncherHotkeyError> {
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
