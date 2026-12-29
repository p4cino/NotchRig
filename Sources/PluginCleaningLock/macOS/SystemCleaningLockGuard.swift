#if os(macOS)
  import AppKit
  import ApplicationServices
  import Carbon.HIToolbox
  import Foundation
  import SwiftUI
  import Synchronization

  struct SystemCleaningLockPermissionClient: CleaningLockPermissionClient {
    func isTrusted() -> Bool {
      AXIsProcessTrusted()
    }

    func requestAccess() -> Bool {
      let promptKey = "AXTrustedCheckOptionPrompt" as CFString
      let options = [promptKey: kCFBooleanTrue as Any] as CFDictionary
      return AXIsProcessTrustedWithOptions(options)
    }
  }

  /// Bridges the C `CGEventTapCallBack` safely without `@unchecked Sendable` or `@MainActor`
  /// traps.
  private final class CleaningLockTapBridge: Sendable {
    private struct State: Sendable {
      var isDisabled = false
      var tracker = CleaningLockEscapeTracker()
    }

    private let state = Mutex(State())
    private let monotonicNow: @Sendable () -> TimeInterval
    private let onEvent: @MainActor @Sendable (CleaningLockGuardEvent) -> Void

    init(
      monotonicNow: @escaping @Sendable () -> TimeInterval,
      onEvent: @escaping @MainActor @Sendable (CleaningLockGuardEvent) -> Void
    ) {
      self.monotonicNow = monotonicNow
      self.onEvent = onEvent
    }

    func markDisabled() {
      state.withLock { $0.isDisabled = true }
    }

    func handleCallback(
      type: CGEventType,
      event: CGEvent
    ) -> Unmanaged<CGEvent>? {
      if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        let shouldNotify = state.withLock { state -> Bool in
          if state.isDisabled { return false }
          state.isDisabled = true
          return true
        }
        if shouldNotify {
          let guardEvent: CleaningLockGuardEvent =
            type == .tapDisabledByTimeout ? .tapDisabledByTimeout : .tapDisabledByUserInput
          dispatch(guardEvent)
        }
        return Unmanaged.passUnretained(event)
      }

      if state.withLock({ $0.isDisabled }) {
        return Unmanaged.passUnretained(event)
      }

      if type == .keyDown {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        if keyCode == Int64(kVK_Escape) {
          let isAutoRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
          let now = monotonicNow()
          let outcome = state.withLock { state -> (count: Int, unlocked: Bool, disabled: Bool) in
            if state.isDisabled { return (0, false, true) }
            let result = state.tracker.recordEscapeKeyDown(at: now, isAutoRepeat: isAutoRepeat)
            if result.unlocked {
              state.isDisabled = true
            }
            return (result.count, result.unlocked, false)
          }
          if outcome.disabled {
            return Unmanaged.passUnretained(event)
          }
          if outcome.unlocked {
            // `state.isDisabled` is already true, so every subsequent callback passes events
            // through immediately while MainActor runs synchronous `deactivate()` on the next turn.
            dispatch(
              .escapeKeyDown(
                isAutoRepeat: isAutoRepeat,
                monotonicNow: now,
                triggeredFailsafe: true
              )
            )
            // Always pass the 5th Esc through unmodified.
            return Unmanaged.passUnretained(event)
          }
          dispatch(
            .escapeKeyDown(
              isAutoRepeat: isAutoRepeat,
              monotonicNow: now,
              triggeredFailsafe: false
            )
          )
          // Swallow non-final Esc only AFTER updating the failsafe counter above.
          return nil
        }
      }

      // Swallow all other matched keyboard/pointer events while locked.
      return nil
    }

    private func dispatch(_ event: CleaningLockGuardEvent) {
      let handler = onEvent
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          handler(event)
        }
      }
    }

    /// Pure `nonisolated static` C function trampoline required by Swift 6 strict concurrency.
    nonisolated static let tapCallback: CGEventTapCallBack = { _, type, event, userInfo in
      guard let userInfo else {
        return Unmanaged.passUnretained(event)
      }
      let bridge = Unmanaged<CleaningLockTapBridge>.fromOpaque(userInfo).takeUnretainedValue()
      return bridge.handleCallback(type: type, event: event)
    }
  }

  /// Observable state rendered inside each display's full-screen translucent cleaning overlay.
  @Observable
  @MainActor
  private final class CleaningLockOverlayState {
    var escapeCount = 0
    var requiredEscapes = CleaningLockEscapeTracker.requiredPresses
    var autoUnlockAt: Date

    init(autoUnlockAt: Date) {
      self.autoUnlockAt = autoUnlockAt
    }
  }

  private struct CleaningLockOverlayView: View {
    let state: CleaningLockOverlayState

    var body: some View {
      ZStack {
        Color.black.opacity(0.62)
          .ignoresSafeArea()
        VStack(spacing: 14) {
          Image(systemName: "lock.shield.fill")
            .font(.system(size: 44, weight: .semibold))
            .foregroundStyle(.white)
          Text(L10n.string("Cleaning Lock Active"))
            .font(.largeTitle.weight(.semibold))
            .foregroundStyle(.white)
          Text(
            L10n.format("Press Esc %lld times within 5 seconds to unlock.", state.requiredEscapes)
          )
          .font(.title3)
          .foregroundStyle(.white.opacity(0.88))
          if state.escapeCount > 0 {
            Text(
              L10n.format(
                "%lld / %lld Esc presses detected", state.escapeCount, state.requiredEscapes)
            )
            .font(.headline.monospacedDigit())
            .foregroundStyle(.orange)
          }
          TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let remaining = max(0, Int(ceil(state.autoUnlockAt.timeIntervalSince(context.date))))
            Text(L10n.format("Auto-unlocks in %llds", remaining))
              .font(.callout.monospacedDigit())
              .foregroundStyle(.white.opacity(0.7))
          }
        }
        .padding(32)
      }
    }
  }

  /// Installs a `CGEventTap` plus full-screen translucent overlay windows across all displays.
  ///
  /// Teardown order in `deactivate()`:
  /// 1. Mark bridge disabled under `Mutex` so in-flight callbacks pass through immediately.
  /// 2. Disable tap port (`CGEvent.tapEnable(false)`).
  /// 3. Remove `CFRunLoopSource` from main run loop.
  /// 4. Invalidate `CFMachPort`.
  /// 5. Close overlay windows (`isReleasedWhenClosed = false`).
  /// 6. Remove workspace / distributed / screen-parameter observers.
  /// 7. Release retained `Unmanaged<CleaningLockTapBridge>` exactly once.
  @MainActor
  final class SystemCleaningLockGuard: CleaningLockGuard {
    private var tapPort: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var bridgePointer: UnsafeMutableRawPointer?
    private var overlayWindows: [NSWindow] = []
    private var overlayState: CleaningLockOverlayState?
    private var workspaceObservers: [any NSObjectProtocol] = []
    private var distributedObservers: [any NSObjectProtocol] = []
    private var notificationObservers: [any NSObjectProtocol] = []

    /// Explicit mask (never `~0`) covering keyboard and pointer events while limiting tap load.
    private static var eventMask: CGEventMask {
      let types: [CGEventType] = [
        .keyDown,
        .keyUp,
        .flagsChanged,
        .leftMouseDown,
        .leftMouseUp,
        .leftMouseDragged,
        .rightMouseDown,
        .rightMouseUp,
        .rightMouseDragged,
        .otherMouseDown,
        .otherMouseUp,
        .otherMouseDragged,
        .scrollWheel,
        .mouseMoved,
      ]
      return types.reduce(0) { mask, type in
        mask | (CGEventMask(1) << type.rawValue)
      }
    }

    func isSecureEventInputEnabled() -> Bool {
      IsSecureEventInputEnabled()
    }

    isolated deinit {
      deactivate()
    }

    func activate(
      autoUnlockAt: Date,
      clock: CleaningLockClock,
      onEvent: @escaping @MainActor @Sendable (CleaningLockGuardEvent) -> Void
    ) -> Bool {
      deactivate()

      let bridge = CleaningLockTapBridge(monotonicNow: clock.uptime, onEvent: onEvent)
      let rawPointer = Unmanaged.passRetained(bridge).toOpaque()

      guard
        let port = CGEvent.tapCreate(
          tap: .cgSessionEventTap,
          place: .headInsertEventTap,
          options: .defaultTap,
          eventsOfInterest: Self.eventMask,
          callback: CleaningLockTapBridge.tapCallback,
          userInfo: rawPointer
        )
      else {
        Unmanaged<CleaningLockTapBridge>.fromOpaque(rawPointer).release()
        return false
      }

      guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
        CFMachPortInvalidate(port)
        Unmanaged<CleaningLockTapBridge>.fromOpaque(rawPointer).release()
        return false
      }

      self.tapPort = port
      self.runLoopSource = source
      self.bridgePointer = rawPointer

      CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
      CGEvent.tapEnable(tap: port, enable: true)

      installObservers(onEvent: onEvent)
      showOverlays(autoUnlockAt: autoUnlockAt)
      return true
    }

    func updateOverlay(escapeCount: Int, requiredEscapes: Int, autoUnlockAt: Date) {
      overlayState?.escapeCount = escapeCount
      overlayState?.requiredEscapes = requiredEscapes
      overlayState?.autoUnlockAt = autoUnlockAt
    }

    func deactivate() {
      if let pointer = bridgePointer {
        let bridge = Unmanaged<CleaningLockTapBridge>.fromOpaque(pointer).takeUnretainedValue()
        bridge.markDisabled()
      }

      if let port = tapPort {
        CGEvent.tapEnable(tap: port, enable: false)
      }

      if let source = runLoopSource {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        runLoopSource = nil
      }

      if let port = tapPort {
        CFMachPortInvalidate(port)
        tapPort = nil
      }

      for window in overlayWindows {
        window.orderOut(nil)
        window.close()
      }
      overlayWindows.removeAll()
      overlayState = nil

      let workspaceCenter = NSWorkspace.shared.notificationCenter
      for observer in workspaceObservers {
        workspaceCenter.removeObserver(observer)
      }
      workspaceObservers.removeAll()

      let distributedCenter = DistributedNotificationCenter.default()
      for observer in distributedObservers {
        distributedCenter.removeObserver(observer)
      }
      distributedObservers.removeAll()

      let defaultCenter = NotificationCenter.default
      for observer in notificationObservers {
        defaultCenter.removeObserver(observer)
      }
      notificationObservers.removeAll()

      if let pointer = bridgePointer {
        bridgePointer = nil
        Unmanaged<CleaningLockTapBridge>.fromOpaque(pointer).release()
      }
    }

    private func installObservers(
      onEvent: @escaping @MainActor @Sendable (CleaningLockGuardEvent) -> Void
    ) {
      let workspaceCenter = NSWorkspace.shared.notificationCenter
      let sleepNames: [Notification.Name] = [
        NSWorkspace.willSleepNotification,
        NSWorkspace.screensDidSleepNotification,
        NSWorkspace.sessionDidResignActiveNotification,
      ]
      for name in sleepNames {
        let token = workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { _ in
          MainActor.assumeIsolated { onEvent(.systemSleep) }
        }
        workspaceObservers.append(token)
      }

      let screenLockToken = DistributedNotificationCenter.default().addObserver(
        forName: Notification.Name("com.apple.screenIsLocked"),
        object: nil,
        queue: .main
      ) { _ in
        MainActor.assumeIsolated { onEvent(.systemSleep) }
      }
      distributedObservers.append(screenLockToken)

      let displayToken = NotificationCenter.default.addObserver(
        forName: NSApplication.didChangeScreenParametersNotification,
        object: nil,
        queue: .main
      ) { _ in
        MainActor.assumeIsolated { onEvent(.displayConfigurationChanged) }
      }
      notificationObservers.append(displayToken)
    }

    private func showOverlays(autoUnlockAt: Date) {
      let sharedState = CleaningLockOverlayState(autoUnlockAt: autoUnlockAt)
      self.overlayState = sharedState

      for screen in NSScreen.screens {
        let window = NSWindow(
          contentRect: screen.frame,
          styleMask: .borderless,
          backing: .buffered,
          defer: false,
          screen: screen
        )
        // Required so calling close() does not trigger an ARC double-release.
        window.isReleasedWhenClosed = false
        window.level = .screenSaver
        window.isOpaque = false
        window.backgroundColor = .clear
        window.ignoresMouseEvents = false
        window.sharingType = .none
        window.collectionBehavior = [
          .canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle,
        ]
        window.contentView = NSHostingView(rootView: CleaningLockOverlayView(state: sharedState))
        window.setFrame(screen.frame, display: true)
        window.orderFrontRegardless()
        overlayWindows.append(window)
      }
    }
  }
#endif
