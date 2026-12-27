import Foundation

/// Builds a sanitized argument array for invoking `whisper-cli` directly via `posix_spawn`
/// without any shell interpolation.
enum WhisperArgvBuilder {
  static let maxPathBytes = 4096

  enum PathError: Error, Equatable {
    case empty
    case notAbsolute
    case containsUnsafeCharacter
    case tooLong
    case invalidModelExtension
  }

  /// Validates an absolute path with no NUL bytes or newlines.
  static func validatePath(_ rawPath: String) throws -> String {
    let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { throw PathError.empty }
    guard trimmed.utf8.count <= maxPathBytes else { throw PathError.tooLong }
    guard !trimmed.utf8.contains(0), !trimmed.contains("\n"), !trimmed.contains("\r") else {
      throw PathError.containsUnsafeCharacter
    }
    guard trimmed.hasPrefix("/") else { throw PathError.notAbsolute }
    return trimmed
  }

  /// Validates that `modelPath` is an absolute `.bin` file path.
  static func validateModelPath(_ rawPath: String) throws -> String {
    let path = try validatePath(rawPath)
    guard path.lowercased().hasSuffix(".bin") else {
      throw PathError.invalidModelExtension
    }
    return path
  }

  /// Builds `argv` (including `argv[0] = executablePath`).
  static func buildArgv(
    executablePath: String,
    modelPath: String,
    wavPath: String,
    language: VoiceLanguage
  ) throws -> [String] {
    let exec = try validatePath(executablePath)
    let model = try validateModelPath(modelPath)
    let wav = try validatePath(wavPath)
    return [
      exec,
      "-m", model,
      "-f", wav,
      "-l", language.whisperCode,
      "--no-timestamps",
      "--no-prints",
    ]
  }
}
