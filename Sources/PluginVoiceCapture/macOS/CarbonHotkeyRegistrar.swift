#if os(macOS)
  import Carbon.HIToolbox
  import Foundation
  import Synchronization

  /// Opt-in global shortcut registrar for `⌥ Space` using Carbon `RegisterEventHotKey`.
  ///
  /// The handler trampoline is `nonisolated static`, checks `EventHotKeyID` signature/id, and
  /// `RemoveEventHandler` + `UnregisterEventHotKey` always execute synchronously before releasing
  /// the retained callback box.
  @MainActor
  final class CarbonHotkeyRegistrar: VoiceHotkeyRegistrar {
    private nonisolated static let hotKeySignature: OSType = 0x4E48_5643  // "NHVC"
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

    func register(onTrigger: @escaping @MainActor @Sendable () -> Void) -> Bool {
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
        return false
      }

      let hotKeyID = EventHotKeyID(signature: Self.hotKeySignature, id: Self.hotKeyIDValue)
      var registeredRef: EventHotKeyRef?
      let registerStatus = RegisterEventHotKey(
        UInt32(kVK_Space),
        UInt32(optionKey),
        hotKeyID,
        GetApplicationEventTarget(),
        0,
        &registeredRef
      )
      guard registerStatus == noErr, let registeredRef else {
        RemoveEventHandler(installedHandler)
        Unmanaged<CallbackBox>.fromOpaque(userData).release()
        return false
      }

      retainedBox = userData
      eventHandlerRef = installedHandler
      hotKeyRef = registeredRef
      return true
    }

    func unregister() {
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

    deinit {
      // MainActor deinit may not run on main actor in Swift 6; unregister() is called in stop().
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
            hotKeyID.signature == CarbonHotkeyRegistrar.hotKeySignature,
            hotKeyID.id == CarbonHotkeyRegistrar.hotKeyIDValue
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
