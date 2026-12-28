#if os(macOS)
  import AppKit
  import Carbon.HIToolbox
  import CoreGraphics
  import Foundation

  /// The general pasteboard for the paste fallback.
  ///
  /// The transcript is written as one item that also carries `org.nspasteboard.TransientType` and
  /// `org.nspasteboard.ConcealedType`, which clipboard managers honour by skipping the item.
  @MainActor
  final class SystemVoicePasteboard: VoicePasteboardAccess {
    private let pasteboard: NSPasteboard

    init(pasteboard: NSPasteboard = .general) {
      self.pasteboard = pasteboard
    }

    var changeCount: Int { pasteboard.changeCount }

    func snapshot() -> VoicePasteboardSnapshot {
      var items: [VoicePasteboardSnapshot.Item] = []
      var total = 0
      var isComplete = true
      for item in pasteboard.pasteboardItems ?? [] {
        var entries: [VoicePasteboardSnapshot.Entry] = []
        for type in item.types {
          // Stop reading once the cap is exceeded: the snapshot is then refused anyway.
          if total > VoicePasteboardPolicy.maxSnapshotBytes {
            isComplete = false
            break
          }
          guard let data = item.data(forType: type) else {
            isComplete = false
            continue
          }
          total += data.count
          entries.append(VoicePasteboardSnapshot.Entry(type: type.rawValue, data: data))
        }
        items.append(VoicePasteboardSnapshot.Item(entries: entries))
      }
      return VoicePasteboardSnapshot(items: items, isComplete: isComplete)
    }

    func writeTransientText(_ text: String) -> Int? {
      let item = NSPasteboardItem()
      guard item.setString(text, forType: .string) else { return nil }
      for marker in VoicePasteboardPolicy.concealmentTypes {
        guard item.setData(Data(), forType: NSPasteboard.PasteboardType(marker)) else {
          return nil
        }
      }
      pasteboard.clearContents()
      guard pasteboard.writeObjects([item]) else { return nil }
      return pasteboard.changeCount
    }

    func restore(_ snapshot: VoicePasteboardSnapshot) -> Bool {
      pasteboard.clearContents()
      guard !snapshot.isEmpty else { return true }
      var allTypesWritten = true
      let items = snapshot.items.map { stored -> NSPasteboardItem in
        let item = NSPasteboardItem()
        for entry in stored.entries
        where !item.setData(entry.data, forType: NSPasteboard.PasteboardType(entry.type)) {
          allTypesWritten = false
        }
        return item
      }
      return pasteboard.writeObjects(items) && allTypesWritten
    }
  }

  /// Posts Cmd+V with `CGEvent`. Requires Accessibility trust, which the caller has verified.
  @MainActor
  final class SystemVoiceKeystrokePoster: VoiceKeystrokePoster {
    func postPasteShortcut() -> Bool {
      // A private-state source ignores the modifiers the user may still be holding (for example
      // Option from the ⌥ Space shortcut), so exactly Cmd+V is delivered.
      guard
        let source = CGEventSource(stateID: .privateState),
        let down = CGEvent(
          keyboardEventSource: source, virtualKey: Self.pasteKeyCode(source: source),
          keyDown: true),
        let up = CGEvent(
          keyboardEventSource: source, virtualKey: Self.pasteKeyCode(source: source),
          keyDown: false)
      else { return false }
      down.flags = .maskCommand
      up.flags = .maskCommand
      down.post(tap: .cghidEventTap)
      up.post(tap: .cghidEventTap)
      return true
    }

    /// The key that types "v" on the ASCII-capable layout macOS uses for Command shortcuts, so
    /// Cmd+V is Paste on Dvorak, Colemak and AZERTY too. Falls back to the ANSI position of V.
    static func pasteKeyCode(source: CGEventSource) -> CGKeyCode {
      let fallback = CGKeyCode(kVK_ANSI_V)
      guard
        let layoutSource = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?
          .takeRetainedValue(),
        let rawData = TISGetInputSourceProperty(layoutSource, kTISPropertyUnicodeKeyLayoutData)
      else { return fallback }
      let layoutData = Unmanaged<CFData>.fromOpaque(rawData).takeUnretainedValue()
      guard let bytes = CFDataGetBytePtr(layoutData) else { return fallback }
      let keyboardType = source.keyboardType
      // `layoutData` belongs to `layoutSource`: keep the source alive for the whole scan.
      return withExtendedLifetime(layoutSource) {
        bytes.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout in
          for code in 0..<UInt16(128) {
            var deadKeys: UInt32 = 0
            var length = 0
            var chars = [UniChar](repeating: 0, count: 4)
            let status = UCKeyTranslate(
              layout, code, UInt16(kUCKeyActionDown), 0, keyboardType,
              OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, chars.count, &length, &chars)
            if status == noErr, length == 1, chars[0] == UniChar(UInt8(ascii: "v")) {
              return CGKeyCode(code)
            }
          }
          return fallback
        }
      }
    }
  }
#endif
