import Foundation

enum TeleprompterScriptError: Error, Equatable {
  /// More than `TeleprompterLimits.maxScriptBytes` bytes of UTF-8.
  case tooLarge
  case writeFailed

  var message: String {
    switch self {
    case .tooLarge:
      L10n.format(
        "The script is longer than %lld KiB.", TeleprompterLimits.maxScriptBytes / 1024)
    case .writeFailed:
      L10n.string("The script could not be saved on this Mac.")
    }
  }
}

/// What the store found. A script that cannot be read is not an error for the user, who can
/// still write a new one, so the problem is reported next to the fallback text.
struct TeleprompterScriptLoad: Equatable, Sendable {
  var text: String
  var notice: String?
}

/// The one place the script is kept. Local only.
@MainActor
protocol TeleprompterScriptStore: AnyObject {
  /// Never throws. A missing file gives an empty script.
  func load() -> TeleprompterScriptLoad
  func save(_ text: String) throws(TeleprompterScriptError)
}

/// `script.json` in a folder of the user's Application Support. The folder is private to the
/// user (mode 0700) and the file is replaced atomically, so a crash keeps the previous script.
///
/// The file is at most 64 KiB of text, so reading and writing it on the main actor is cheap.
@MainActor
final class FileTeleprompterScriptStore: TeleprompterScriptStore {
  static let fileName = "script.json"

  private struct Payload: Codable {
    var version = 1
    var text: String
  }

  private let directory: URL

  /// - Parameter directory: Defaults to `Application Support/NotchRig/PluginTeleprompter`.
  init(directory: URL = FileTeleprompterScriptStore.defaultDirectory) {
    self.directory = directory
  }

  static var defaultDirectory: URL {
    // `URL.applicationSupportDirectory` does not exist in swift-corelibs-foundation (Linux).
    let base =
      FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    return
      base
      .appending(path: "NotchRig", directoryHint: .isDirectory)
      .appending(path: "PluginTeleprompter", directoryHint: .isDirectory)
  }

  private var file: URL { directory.appending(path: Self.fileName, directoryHint: .notDirectory) }

  func load() -> TeleprompterScriptLoad {
    let path = file.path(percentEncoded: false)
    // `lstat` semantics: a symbolic link or anything but a regular file is not our file.
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else {
      return TeleprompterScriptLoad(text: "")
    }
    guard attributes[.type] as? FileAttributeType == .typeRegular,
      let size = attributes[.size] as? Int, size <= TeleprompterLimits.maxFileBytes,
      let data = try? Data(contentsOf: file),
      let payload = try? JSONDecoder().decode(Payload.self, from: data),
      payload.text.utf8.count <= TeleprompterLimits.maxScriptBytes
    else {
      return TeleprompterScriptLoad(
        text: "",
        notice: L10n.string("The saved script could not be read. Write a new one in Settings."))
    }
    return TeleprompterScriptLoad(text: payload.text)
  }

  func save(_ text: String) throws(TeleprompterScriptError) {
    guard text.utf8.count <= TeleprompterLimits.maxScriptBytes else { throw .tooLarge }
    do {
      try FileManager.default.createDirectory(
        at: directory, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      let data = try JSONEncoder().encode(Payload(text: text))
      try data.write(to: file, options: .atomic)
    } catch {
      throw .writeFailed
    }
  }
}
