import Foundation

/// Status of the progressive local file search query.
public enum FileSearchStatus: Equatable, Sendable {
  case idle
  case searching
  case finished
  case restricted(message: String)
  case failed(message: String)

  public var message: String? {
    switch self {
    case .idle, .searching, .finished:
      nil
    case .restricted(let message), .failed(let message):
      message
    }
  }
}

/// Failure returned by `LauncherOpener` when launching or copying an item fails.
public enum LauncherOpenError: Error, Equatable, Sendable {
  case invalidTarget(String)
  case failed(String)

  public var userMessage: String {
    switch self {
    case .invalidTarget(let message), .failed(let message):
      message
    }
  }
}

/// Human-readable description of local file search scope and privacy behavior.
public enum LauncherFileSearchScope {
  public static let summary =
    L10n.string(
      "Searches filenames locally in your home folder using Spotlight (NSMetadataQuery) with no custom content indexing. Nothing leaves this Mac. Protected folders (Desktop, Documents, Downloads, iCloud Drive) appear only if macOS allows Notch Hub to read them in System Settings › Privacy & Security › Files & Folders."
    )

  public static let shortHint = L10n.string(
    "Apps, snippets, settings & readable home-folder files (local only)")
}

/// Supplies installed applications lazily on first search or refresh (never at `start()`).
@MainActor
public protocol ApplicationIndexProvider: AnyObject {
  func loadApplications() async -> [LauncherApplication]
  func cancel()
}

/// Progressive local file search provider (`NSMetadataQuery` on macOS).
@MainActor
public protocol FileSearchProvider: AnyObject {
  func startSearch(
    query: String,
    generation: UInt64,
    onResults: @escaping @MainActor @Sendable (UInt64, [LauncherFileMatch], Bool) -> Void,
    onStatus: @escaping @MainActor @Sendable (UInt64, FileSearchStatus) -> Void
  )
  func stopSearch()
}

/// Opens applications, files, validated System Settings panes, or copies snippets to clipboard.
@MainActor
public protocol LauncherOpener: AnyObject {
  @discardableResult
  func openApplication(at path: String) -> Result<Void, LauncherOpenError>
  @discardableResult
  func openFile(at path: String) -> Result<Void, LauncherOpenError>
  @discardableResult
  func openSystemSetting(urlString: String) -> Result<Void, LauncherOpenError>
  @discardableResult
  func copySnippet(_ body: String) -> Result<Void, LauncherOpenError>
}

/// Presents and dismisses the floating launcher panel.
@MainActor
public protocol LauncherPresenter: AnyObject {
  func present(model: LauncherModel, hideFromScreenCapture: Bool)
  func dismiss()
}

/// Injected platform services for `LauncherModel`. Tests substitute fakes.
struct LauncherServices {
  var snippetStore: any SnippetStore
  var applicationIndex: any ApplicationIndexProvider
  var fileSearch: any FileSearchProvider
  var opener: any LauncherOpener
  var presenter: any LauncherPresenter
  var hotkeyRegistrar: any LauncherHotkeyRegistrar
  var now: @MainActor () -> Date
  var makeID: @MainActor () -> UUID
}
