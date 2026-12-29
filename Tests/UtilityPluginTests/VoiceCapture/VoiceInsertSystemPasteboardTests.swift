#if os(macOS)
  import AppKit
  import Foundation
  import Testing

  @testable import PluginVoiceCapture

  /// Exercises the real adapter against a private, uniquely named pasteboard. It never touches the
  /// general pasteboard and posts no key event.
  @MainActor
  struct VoiceInsertSystemPasteboardTests {
    private func makePasteboard() -> NSPasteboard {
      NSPasteboard(name: NSPasteboard.Name("dev.notchhub.tests.voice-insert.\(UUID().uuidString)"))
    }

    @Test func transientTextCarriesTheConcealmentMarkers() throws {
      let board = makePasteboard()
      defer { board.releaseGlobally() }
      let adapter = SystemVoicePasteboard(pasteboard: board)

      let count = try #require(adapter.writeTransientText("dictated words"))
      #expect(count == board.changeCount)
      let types = Set(board.types?.map(\.rawValue) ?? [])
      #expect(types.contains("org.nspasteboard.TransientType"))
      #expect(types.contains("org.nspasteboard.ConcealedType"))
      #expect(board.string(forType: .string) == "dictated words")
    }

    @Test func snapshotAndRestoreRoundTripEveryItemAndType() throws {
      let board = makePasteboard()
      defer { board.releaseGlobally() }
      let adapter = SystemVoicePasteboard(pasteboard: board)

      board.clearContents()
      let first = NSPasteboardItem()
      first.setString("original text", forType: .string)
      first.setData(Data([1, 2, 3, 4]), forType: NSPasteboard.PasteboardType("public.png"))
      let second = NSPasteboardItem()
      second.setString("second item", forType: .string)
      #expect(board.writeObjects([first, second]))

      let snapshot = adapter.snapshot()
      #expect(snapshot.isComplete)
      #expect(snapshot.items.count == 2)

      _ = adapter.writeTransientText("replacement")
      #expect(board.string(forType: .string) == "replacement")

      #expect(adapter.restore(snapshot))
      let restored = adapter.snapshot()
      #expect(restored.items.count == 2)
      #expect(
        restored.items[0].entries.contains {
          $0.type == "public.png" && $0.data == Data([1, 2, 3, 4])
        })
      #expect(board.pasteboardItems?.first?.string(forType: .string) == "original text")
      #expect(board.pasteboardItems?.last?.string(forType: .string) == "second item")
    }

    @Test func pasteKeyCodeIsAValidVirtualKey() throws {
      let source = try #require(CGEventSource(stateID: .privateState))
      #expect(SystemVoiceKeystrokePoster.pasteKeyCode(source: source) < 128)
    }

    @Test func restoringAnEmptySnapshotClearsThePasteboard() throws {
      let board = makePasteboard()
      defer { board.releaseGlobally() }
      let adapter = SystemVoicePasteboard(pasteboard: board)
      let empty = adapter.snapshot()
      #expect(empty.isEmpty)

      _ = adapter.writeTransientText("x")
      #expect(adapter.restore(empty))
      #expect(board.pasteboardItems?.isEmpty ?? true)
    }
  }
#endif
