#if os(macOS)
  import AppKit
  import ApplicationServices
  import Carbon.HIToolbox
  import Foundation

  /// Reads who is frontmost without ever activating, focusing or hiding anything.
  @MainActor
  final class SystemVoiceInsertAppProvider: VoiceInsertAppProvider {
    var ownIdentity: VoiceInsertOwnIdentity {
      VoiceInsertOwnIdentity(
        processID: ProcessInfo.processInfo.processIdentifier,
        bundleIdentifier: Bundle.main.bundleIdentifier
      )
    }

    var isOwnWindowKey: Bool {
      NSApp?.keyWindow != nil
    }

    func frontmostApplication() -> VoiceInsertTarget? {
      guard let app = NSWorkspace.shared.frontmostApplication, !app.isTerminated else {
        return nil
      }
      return VoiceInsertTarget(
        processID: app.processIdentifier,
        bundleIdentifier: app.bundleIdentifier,
        name: app.localizedName ?? app.bundleIdentifier ?? "App"
      )
    }
  }

  /// `AXUIElement` access to the focused element of one app. Every call is bounded by a short
  /// messaging timeout so a hung target cannot block the main thread for long.
  @MainActor
  final class SystemVoiceInsertAccessibility: VoiceInsertAccessibility {
    private static let messagingTimeout: Float = 0.5

    func isTrusted() -> Bool {
      AXIsProcessTrusted()
    }

    func requestTrustPrompt() -> Bool {
      let promptKey = "AXTrustedCheckOptionPrompt" as CFString
      let options = [promptKey: kCFBooleanTrue as Any] as CFDictionary
      return AXIsProcessTrustedWithOptions(options)
    }

    func systemFocusedProcessID() -> Int32? {
      let systemWide = AXUIElementCreateSystemWide()
      AXUIElementSetMessagingTimeout(systemWide, Self.messagingTimeout)
      var value: CFTypeRef?
      guard
        AXUIElementCopyAttributeValue(
          systemWide, kAXFocusedUIElementAttribute as CFString, &value) == .success,
        let value, CFGetTypeID(value) == AXUIElementGetTypeID()
      else { return nil }
      // The type ID was checked above, so this bridge cannot fail.
      let element = value as! AXUIElement
      var pid: pid_t = 0
      guard AXUIElementGetPid(element, &pid) == .success else { return nil }
      return pid
    }

    func isSecureEventInputEnabled() -> Bool {
      IsSecureEventInputEnabled()
    }

    func probeFocusedElement(of processID: Int32) -> VoiceInsertFocusProbe {
      switch focusedElement(of: processID) {
      case .failure(let status):
        return .unavailable(status)
      case .success(let element):
        var elementPID: pid_t = 0
        guard AXUIElementGetPid(element, &elementPID) == .success else {
          return .unavailable(.invalidElement)
        }
        let role: String?
        let subrole: String?
        switch readRoleAndSubrole(of: element) {
        case .failure(let status): return .unavailable(status)
        case .success(let pair): (role, subrole) = pair
        }
        var settable: DarwinBoolean = false
        let settableStatus = AXUIElementIsAttributeSettable(
          element, kAXSelectedTextAttribute as CFString, &settable)
        return .element(
          VoiceInsertFocusInfo(
            processID: elementPID,
            role: role,
            subrole: subrole,
            isSelectedTextSettable: settableStatus == .success && settable.boolValue
          ))
      }
    }

    func setSelectedText(
      _ text: String,
      inFocusedElementOf processID: Int32
    ) -> VoiceInsertAXStatus {
      let element: AXUIElement
      switch focusedElement(of: processID) {
      case .failure(let status):
        return status == .apiDisabled ? .apiDisabled : .focusReverifyFailed
      case .success(let focused): element = focused
      }

      // Re-verify right before writing: the focus must still be in the target app and must not be
      // a secure field. `.invalidElement` never falls back to the clipboard.
      var elementPID: pid_t = 0
      guard AXUIElementGetPid(element, &elementPID) == .success, elementPID == processID else {
        return .invalidElement
      }
      let role: String?
      let subrole: String?
      switch readRoleAndSubrole(of: element) {
      case .failure: return .focusReverifyFailed
      case .success(let pair): (role, subrole) = pair
      }
      guard role != nil else { return .focusReverifyFailed }
      if VoiceInsertFieldPolicy.isSecure(role: role, subrole: subrole) {
        return .secureFieldRefused
      }

      let result = AXUIElementSetAttributeValue(
        element, kAXSelectedTextAttribute as CFString, text as CFString)
      return VoiceInsertAXStatus(rawCode: result.rawValue)
    }

    private func focusedElement(of processID: Int32) -> Result<AXUIElement, VoiceInsertAXStatus> {
      let application = AXUIElementCreateApplication(processID)
      AXUIElementSetMessagingTimeout(application, Self.messagingTimeout)
      var value: CFTypeRef?
      let status = AXUIElementCopyAttributeValue(
        application, kAXFocusedUIElementAttribute as CFString, &value)
      guard status == .success else {
        return .failure(VoiceInsertAXStatus(rawCode: status.rawValue))
      }
      guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
        return .failure(.noValue)
      }
      // The type ID was checked above, so this bridge cannot fail.
      let element = value as! AXUIElement
      AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
      return .success(element)
    }

    /// Reads role and subrole. A missing attribute (`noValue`, `attributeUnsupported`) is a valid
    /// `nil`; any other failure, such as a timeout, means the element could not be inspected.
    private func readRoleAndSubrole(
      of element: AXUIElement
    ) -> Result<(role: String?, subrole: String?), VoiceInsertAXStatus> {
      switch stringAttribute(kAXRoleAttribute, of: element) {
      case .failure(let status): return .failure(status)
      case .success(let role):
        switch stringAttribute(kAXSubroleAttribute, of: element) {
        case .failure(let status): return .failure(status)
        case .success(let subrole): return .success((role, subrole))
        }
      }
    }

    private func stringAttribute(
      _ name: String,
      of element: AXUIElement
    ) -> Result<String?, VoiceInsertAXStatus> {
      var value: CFTypeRef?
      let status = AXUIElementCopyAttributeValue(element, name as CFString, &value)
      switch status {
      case .success: return .success(value as? String)
      case .noValue, .attributeUnsupported: return .success(nil)
      default: return .failure(VoiceInsertAXStatus(rawCode: status.rawValue))
      }
    }
  }

  /// Opens the Accessibility pane of System Settings.
  @MainActor
  final class SystemVoiceInsertSettingsOpener: VoiceInsertSettingsOpener {
    private static let url = URL(
      string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")

    func openAccessibilitySettings() {
      guard let url = Self.url else { return }
      NSWorkspace.shared.open(url)
    }
  }

  @MainActor
  enum SystemVoiceInsertServices {
    static func make() -> VoiceInsertServices {
      VoiceInsertServices(
        apps: SystemVoiceInsertAppProvider(),
        accessibility: SystemVoiceInsertAccessibility(),
        pasteboard: SystemVoicePasteboard(),
        keystrokes: SystemVoiceKeystrokePoster(),
        settings: SystemVoiceInsertSettingsOpener()
      )
    }
  }
#endif
