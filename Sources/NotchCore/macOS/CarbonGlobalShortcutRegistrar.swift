#if os(macOS)
  import Carbon.HIToolbox
  import Foundation
  import MacInputPanelCore
  import NotchPluginSDK

  /// Global shortcut registrar backed by `CarbonHotkeyBridge` (signature `"NHCP"`).
  ///
  /// Requires no Accessibility permission.
  @MainActor
  public final class CarbonGlobalHotkeyRegistrar: GlobalHotkeyRegistrar {
    private static let hotKeySignature: OSType = 0x4E48_4350  // "NHCP"

    private let bridge = CarbonHotkeyBridge(signature: hotKeySignature, id: 1)

    public init() {}

    public var isAvailable: Bool { true }

    public func register(
      _ shortcut: GlobalShortcut,
      onTrigger: @escaping @MainActor @Sendable () -> Void
    ) -> Result<Void, GlobalHotkeyError> {
      guard shortcut.isValid else { return .failure(.unavailable) }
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

    public func unregister() {
      bridge.unregister()
    }
  }
#endif
