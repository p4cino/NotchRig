#if os(macOS)
  import AppKit

  /// Executes launcher actions using public macOS APIs with zero Accessibility permission.
  @MainActor
  final class MacLauncherOpener: LauncherOpener {
    func openApplication(at path: String) -> Result<Void, LauncherOpenError> {
      guard isValidAbsolutePath(path), path.lowercased().hasSuffix(".app") else {
        return .failure(.invalidTarget(L10n.string("Invalid application path.")))
      }
      guard FileManager.default.fileExists(atPath: path) else {
        return .failure(.failed(L10n.string("Application could not be found.")))
      }
      let opened = NSWorkspace.shared.open(URL(fileURLWithPath: path))
      return opened
        ? .success(()) : .failure(.failed(L10n.string("macOS could not open the application.")))
    }

    func openFile(at path: String) -> Result<Void, LauncherOpenError> {
      guard isValidAbsolutePath(path) else {
        return .failure(.invalidTarget(L10n.string("Invalid file path.")))
      }
      guard FileManager.default.fileExists(atPath: path) else {
        return .failure(
          .failed(
            L10n.string(
              "File is unavailable or macOS restricts access. Check System Settings › Privacy & Security › Files & Folders."
            )
          )
        )
      }
      let opened = NSWorkspace.shared.open(URL(fileURLWithPath: path))
      return opened
        ? .success(())
        : .failure(
          .failed(
            L10n.string(
              "macOS could not open the file. Check file permissions or default application."
            )
          )
        )
    }

    func openSystemSetting(urlString: String) -> Result<Void, LauncherOpenError> {
      guard SystemSettingsCatalog.isKnownPaneURL(urlString),
        let url = SystemSettingsCatalog.validatedURL(from: urlString)
      else {
        return .failure(.invalidTarget(L10n.string("Unrecognized System Settings URL.")))
      }
      let opened = NSWorkspace.shared.open(url)
      return opened
        ? .success(()) : .failure(.failed(L10n.string("Could not open System Settings.")))
    }

    func copySnippet(_ body: String) -> Result<Void, LauncherOpenError> {
      let pasteboard = NSPasteboard.general
      pasteboard.clearContents()
      let ok = pasteboard.setString(body, forType: .string)
      return ok
        ? .success(()) : .failure(.failed(L10n.string("Could not copy snippet to clipboard.")))
    }

    private func isValidAbsolutePath(_ path: String) -> Bool {
      !path.isEmpty && path.hasPrefix("/") && !path.utf8.contains(0)
    }
  }
#endif
