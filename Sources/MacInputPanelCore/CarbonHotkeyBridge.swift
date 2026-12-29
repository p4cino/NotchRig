import Foundation

/// Helpers for validating and encoding 4-character Carbon hotkey signatures cross-platform.
public enum CarbonHotkeySignature {
  /// Encodes a 4-character ASCII string (e.g. `"NHCP"`) into a big-endian `UInt32` (`OSType`).
  /// Returns `nil` if the input is not exactly 4 printable ASCII bytes (`0x20...0x7E`).
  public static func fourCharCode(_ value: String) -> UInt32? {
    let bytes = Array(value.utf8)
    guard bytes.count == 4, bytes.allSatisfy({ (0x20...0x7E).contains($0) }) else {
      return nil
    }
    return bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
  }

  /// Decodes a big-endian `UInt32` (`OSType`) back into its 4-character ASCII string when all
  /// bytes are printable ASCII (`0x20...0x7E`).
  public static func string(from code: UInt32) -> String? {
    let bytes: [UInt8] = [
      UInt8((code >> 24) & 0xFF),
      UInt8((code >> 16) & 0xFF),
      UInt8((code >> 8) & 0xFF),
      UInt8(code & 0xFF),
    ]
    guard bytes.allSatisfy({ (0x20...0x7E).contains($0) }) else { return nil }
    return String(bytes: bytes, encoding: .ascii)
  }
}

#if os(macOS)
  import Carbon.HIToolbox
  import Synchronization

  /// Reusable Carbon `RegisterEventHotKey` bridge requiring no Accessibility permission.
  ///
  /// Uses a `nonisolated static` event-handler trampoline that verifies the `EventHotKeyID`
  /// signature and id stored on the retained callback box, guards callbacks with `Mutex<Bool>`,
  /// and synchronously runs `UnregisterEventHotKey` and `RemoveEventHandler` before releasing the
  /// callback box.
  @MainActor
  public final class CarbonHotkeyBridge {
    /// Distinguishes Carbon handler installation failures from hotkey registration conflicts.
    public enum RegistrationFailure: Error, Equatable, Sendable {
      case handlerInstallFailed(OSStatus)
      case conflict(OSStatus)
    }

    private final class CallbackBox: Sendable {
      let signature: OSType
      let id: UInt32
      let isCancelled = Mutex(false)
      let onTrigger: @MainActor @Sendable () -> Void

      init(
        signature: OSType,
        id: UInt32,
        onTrigger: @escaping @MainActor @Sendable () -> Void
      ) {
        self.signature = signature
        self.id = id
        self.onTrigger = onTrigger
      }
    }

    public let signature: OSType
    public let id: UInt32

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var retainedBox: UnsafeMutableRawPointer?

    public var isRegistered: Bool { hotKeyRef != nil }

    public init(signature: OSType, id: UInt32 = 1) {
      self.signature = signature
      self.id = id
    }

    /// Converts standard modifier booleans to Carbon hotkey modifier flags.
    public static func carbonModifiers(
      command: Bool = false,
      option: Bool = false,
      control: Bool = false,
      shift: Bool = false
    ) -> UInt32 {
      var flags: UInt32 = 0
      if command { flags |= UInt32(cmdKey) }
      if option { flags |= UInt32(optionKey) }
      if control { flags |= UInt32(controlKey) }
      if shift { flags |= UInt32(shiftKey) }
      return flags
    }

    /// Registers a global hotkey and returns `noErr` on success or the failing `OSStatus`.
    @discardableResult
    public func register(
      keyCode: UInt32,
      carbonModifiers: UInt32,
      onTrigger: @escaping @MainActor @Sendable () -> Void
    ) -> OSStatus {
      switch registerResult(
        keyCode: keyCode,
        carbonModifiers: carbonModifiers,
        onTrigger: onTrigger
      ) {
      case .success:
        return noErr
      case .failure(.handlerInstallFailed(let status)), .failure(.conflict(let status)):
        return status
      }
    }

    /// Registers a global hotkey, preserving whether failure occurred while installing the event
    /// handler or registering the hotkey itself.
    public func registerResult(
      keyCode: UInt32,
      carbonModifiers: UInt32,
      onTrigger: @escaping @MainActor @Sendable () -> Void
    ) -> Result<Void, RegistrationFailure> {
      unregister()

      let box = CallbackBox(signature: signature, id: id, onTrigger: onTrigger)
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
        box.isCancelled.withLock { $0 = true }
        Unmanaged<CallbackBox>.fromOpaque(userData).release()
        let status = installStatus == noErr ? OSStatus(eventInternalErr) : installStatus
        return .failure(.handlerInstallFailed(status))
      }

      let hotKeyID = EventHotKeyID(signature: signature, id: id)
      var registeredRef: EventHotKeyRef?
      let registerStatus = RegisterEventHotKey(
        keyCode,
        carbonModifiers,
        hotKeyID,
        GetApplicationEventTarget(),
        0,
        &registeredRef
      )
      guard registerStatus == noErr, let registeredRef else {
        box.isCancelled.withLock { $0 = true }
        RemoveEventHandler(installedHandler)
        Unmanaged<CallbackBox>.fromOpaque(userData).release()
        let status = registerStatus == noErr ? OSStatus(eventInternalErr) : registerStatus
        return .failure(.conflict(status))
      }

      retainedBox = userData
      eventHandlerRef = installedHandler
      hotKeyRef = registeredRef
      return .success(())
    }

    /// Synchronously unregisters the hotkey and removes the event handler before releasing the
    /// retained callback box. Safe to call repeatedly.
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
          let box = Unmanaged<CallbackBox>.fromOpaque(rawUserData).takeUnretainedValue()
          guard status == noErr,
            hotKeyID.signature == box.signature,
            hotKeyID.id == box.id
          else {
            return OSStatus(eventNotHandledErr)
          }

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
