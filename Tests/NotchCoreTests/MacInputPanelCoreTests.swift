import MacInputPanelCore
import Testing

struct CarbonHotkeySignatureTests {
  @Test func notchHubSignaturesMatchExpectedFourCharCodesAndAreDistinct() {
    let expected: [(String, UInt32)] = [
      ("NHCP", 0x4E48_4350),
      ("NHLN", 0x4E48_4C4E),
      ("NHMM", 0x4E48_4D4D),
      ("NHVC", 0x4E48_5643),
    ]

    let encoded = expected.map { name, code -> UInt32 in
      let value = CarbonHotkeySignature.fourCharCode(name)
      #expect(value == code)
      #expect(CarbonHotkeySignature.string(from: code) == name)
      return code
    }

    #expect(Set(encoded).count == expected.count)
  }

  @Test func rejectsInvalidFourCharSignatures() {
    #expect(CarbonHotkeySignature.fourCharCode("") == nil)
    #expect(CarbonHotkeySignature.fourCharCode("NHC") == nil)
    #expect(CarbonHotkeySignature.fourCharCode("NHCPP") == nil)
    #expect(CarbonHotkeySignature.fourCharCode("NH\nP") == nil)
    #expect(CarbonHotkeySignature.fourCharCode("NHé") == nil)
    #expect(CarbonHotkeySignature.string(from: 0x0048_4350) == nil)
    #expect(CarbonHotkeySignature.string(from: 0xFF48_4350) == nil)
  }
}

#if os(macOS)
  import AppKit
  import Carbon.HIToolbox

  @MainActor
  struct MacInputPanelCoreTests {
    @Test func floatingInputPanelDefaultFlags() {
      let panel = FloatingInputPanel()
      #expect(panel.canBecomeKey)
      #expect(!panel.canBecomeMain)
      #expect(panel.sharingType == .none)
      #expect(panel.level == .floating)
      #expect(!panel.isOpaque)
      #expect(panel.backgroundColor == .clear)
      #expect(panel.hasShadow)
      #expect(!panel.ignoresMouseEvents)
      #expect(!panel.hidesOnDeactivate)
      #expect(!panel.isReleasedWhenClosed)
      #expect(panel.animationBehavior == .none)
    }

    @Test func floatingInputPanelConfigurableFlags() {
      let panel = FloatingInputPanel(
        acceptsKey: false,
        level: .screenSaver,
        collectionBehavior: [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle],
        hasShadow: false,
        ignoresMouseEvents: true,
        isHiddenFromScreenCapture: false,
        constrainsFrameToScreen: false,
        appearance: NSAppearance(named: .darkAqua)
      )
      #expect(!panel.canBecomeKey)
      #expect(!panel.canBecomeMain)
      #expect(panel.level == .screenSaver)
      #expect(panel.sharingType == .readOnly)
      #expect(!panel.hasShadow)
      #expect(panel.ignoresMouseEvents)
      #expect(panel.appearance?.name == .darkAqua)

      let offscreenRect = NSRect(x: 0, y: 10_000, width: 300, height: 100)
      #expect(panel.constrainFrameRect(offscreenRect, to: nil) == offscreenRect)
    }

    @Test func floatingInputPanelCloseCallbacksRespectFlags() {
      let panel = FloatingInputPanel()
      var closeCount = 0
      panel.onClose = { closeCount += 1 }

      panel.cancelOperation(nil)
      #expect(closeCount == 1)

      panel.resignKey()
      #expect(closeCount == 2)

      panel.closesOnEscape = false
      panel.cancelOperation(nil)
      #expect(closeCount == 2)

      panel.closesOnResignKey = false
      panel.resignKey()
      #expect(closeCount == 2)
    }

    @Test func floatingInputPanelPreservesKeyDuringMarkedText() {
      let panel = FloatingInputPanel(preservesKeyDuringMarkedText: true)
      let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
      panel.contentView = textView
      panel.makeFirstResponder(textView)

      var closeCount = 0
      panel.onClose = { closeCount += 1 }

      textView.setMarkedText(
        "かん",
        selectedRange: NSRange(location: 2, length: 0),
        replacementRange: NSRange(location: 0, length: 0)
      )
      #expect(textView.hasMarkedText())
      panel.resignKey()
      #expect(closeCount == 0)

      textView.unmarkText()
      #expect(!textView.hasMarkedText())
      panel.resignKey()
      #expect(closeCount == 1)
    }

    @Test func carbonHotkeyBridgeModifierFlagsAndIdempotentUnregister() {
      let all = CarbonHotkeyBridge.carbonModifiers(
        command: true, option: true, control: true, shift: true
      )
      #expect(all == UInt32(cmdKey | optionKey | controlKey | shiftKey))
      #expect(CarbonHotkeyBridge.carbonModifiers() == 0)

      let bridge = CarbonHotkeyBridge(signature: 0x4E48_4350)
      #expect(!bridge.isRegistered)
      bridge.unregister()
      bridge.unregister()
      #expect(!bridge.isRegistered)
    }

    @Test func floatingSwiftUIPanelPresenterDismissIsIdempotent() {
      let presenter = FloatingSwiftUIPanelPresenter()
      #expect(presenter.panel == nil)
      presenter.dismiss()
      presenter.dismiss()
      #expect(presenter.panel == nil)
    }
  }
#endif
