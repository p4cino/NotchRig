#if os(macOS)
  import AppKit
  import Darwin
  import Foundation

  @MainActor
  final class MacTerminalPasteboardWriter: TerminalPasteboardWriter {
    func copy(_ text: String) {
      let pasteboard = NSPasteboard.general
      pasteboard.clearContents()
      pasteboard.setString(text, forType: .string)
    }
  }

  struct FileSystemTerminalDirectoryValidator: TerminalDirectoryValidator {
    func isExistingDirectory(path: String) -> Bool {
      var st = stat()
      guard path.withCString({ stat($0, &st) == 0 }) else { return false }
      return (st.st_mode & S_IFMT) == S_IFDIR
    }

    func isExecutableRegularFile(path: String) -> Bool {
      var st = stat()
      guard path.withCString({ stat($0, &st) == 0 }) else { return false }
      guard (st.st_mode & S_IFMT) == S_IFREG else { return false }
      return path.withCString { access($0, X_OK) == 0 }
    }
  }

  extension TerminalServices {
    @MainActor
    static func system() -> TerminalServices {
      TerminalServices(
        runner: MacTerminalProcessRunner(),
        historyStore: FileTerminalHistoryStore(),
        pasteboard: MacTerminalPasteboardWriter(),
        presenter: TerminalInputPanelPresenter(),
        directoryValidator: FileSystemTerminalDirectoryValidator(),
        hostEnvironment: { ProcessInfo.processInfo.environment },
        now: { Date() },
        makeID: { UUID() },
        sleep: { try await Task.sleep(for: .seconds($0), clock: .continuous) }
      )
    }
  }
#endif
