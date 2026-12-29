#if os(macOS)
  import Carbon.HIToolbox
  import Foundation
  import Synchronization
  import NotchPluginSDK

  /// Global shortcut registrar backed by Carbon `RegisterEventHotKey`.
  ///
  /// Requires no Accessibility permission. The handler trampoline is `nonisolated static`, checks
  /// `EventHotKeyID` signature and id, and `UnregisterEventHotKey` + `RemoveEventHandler` always
  /// execute synchronously before releasing the retained callback box.
  @MainActor
  public final class CarbonGlobalHotkeyRegistrar: GlobalHotkeyRegistrar {
    private nonisolated static let hotKeySignature: OSType = 0x4E48_4350  // "NHCP"
    private nonisolated static let hotKeyIDValue: UInt32 = 1

    private final class CallbackBox: Sendable {
      let isCancelled = Mutex(false)
      let onTrigger: @MainActor @Sendable () -> Void

      init(onTrigger: @escaping @MainActor @Sendable () -> Void) {
        self.onTrigger = onTrigger
      }
    }

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var retainedBox: UnsafeMutableRawPointer?

    public init() {}

    public var isAvailable: Bool { true }

    public func register(
      _ shortcut: GlobalShortcut,
      onTrigger: @escaping @MainActor @Sendable () -> Void
    ) -> Result<Void, GlobalHotkeyError> {
      guard shortcut.isValid else { return .failure(.unavailable) }
      unregister()

      let box = CallbackBox(onTrigger: onTrigger)
      let userData = Unmanaged.passRetained(box).toOpaque()

      var eventType = EventTypeSpec(
        eventClass: OSType(kEventClassKeyboard),
        eventKind: UInt32(kEventHotKeyPressed)
      )

      var installedHandler: EventHandlerRef?
      let installStatus = Self.installHandler(
        eventType: &eventType,
        userData: userData,
        outHandler: &installedHandler
      )
      guard installStatus == noErr, let installedHandler else {
        Unmanaged<CallbackBox>.fromOpaque(userData).release()
        return .failure(.unavailable)
      }

      let hotKeyID = EventHotKeyID(signature: Self.hotKeySignature, id: Self.hotKeyIDValue)
      var registeredRef: EventHotKeyRef?
      let registerStatus = RegisterEventHotKey(
        shortcut.keyCode,
        Self.carbonModifiers(for: shortcut.modifiers),
        hotKeyID,
        GetApplicationEventTarget(),
        0,
        &registeredRef
      )
      guard registerStatus == noErr, let registeredRef else {
        box.isCancelled.withLock { $0 = true }
        RemoveEventHandler(installedHandler)
        Unmanaged<CallbackBox>.fromOpaque(userData).release()
        return .failure(.conflict(osStatus: registerStatus))
      }

      retainedBox = userData
      eventHandlerRef = installedHandler
      hotKeyRef = registeredRef
      return .success(())
    }

    public func unregister() {
      if let retainedBox {
        Unmanaged<CallbackBox>.fromOpaque(retainedBox).takeUnretainedValue().isCancelled.withLock {
          $0 = true
        }
      }
      if let hotKeyRef {
        UnregisterEventHotKey(hotKeyRef)
        self.hotKeyRef = nil
      }
      if let eventHandlerRef {
        RemoveEventHandler(eventHandlerRef)
        self.eventHandlerRef = nil
      }
      if let retainedBox {
        self.retainedBox = nil
        Unmanaged<CallbackBox>.fromOpaque(retainedBox).release()
      }
    }

    isolated deinit {
      unregister()
    }

    private static func carbonModifiers(for modifiers: GlobalShortcut.Modifiers) -> UInt32 {
      var flags: UInt32 = 0
      if modifiers.contains(.command) { flags |= UInt32(cmdKey) }
      if modifiers.contains(.option) { flags |= UInt32(optionKey) }
      if modifiers.contains(.control) { flags |= UInt32(controlKey) }
      if modifiers.contains(.shift) { flags |= UInt32(shiftKey) }
      return flags
    }

    private nonisolated static func installHandler(
      eventType: inout EventTypeSpec,
      userData: UnsafeMutableRawPointer,
      outHandler: inout EventHandlerRef?
    ) -> OSStatus {
      InstallEventHandler(
        GetApplicationEventTarget(),
        { _, event, rawUserData -> OSStatus in
          guard let event, let rawUserData else { return OSStatus(eventNotHandledErr) }
          var hotKeyID = EventHotKeyID()
          let status = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hotKeyID
          )
          guard status == noErr,
            hotKeyID.signature == CarbonGlobalHotkeyRegistrar.hotKeySignature,
            hotKeyID.id == CarbonGlobalHotkeyRegistrar.hotKeyIDValue
          else {
            return OSStatus(eventNotHandledErr)
          }

          let box = Unmanaged<CallbackBox>.fromOpaque(rawUserData).takeUnretainedValue()
          guard !box.isCancelled.withLock({ $0 }) else { return noErr }
          Task { @MainActor in
            guard !box.isCancelled.withLock({ $0 }) else { return }
            box.onTrigger()
          }
          return noErr
        },
        1,
        &eventType,
        userData,
        &outHandler
      )
    }
  }
#endif
