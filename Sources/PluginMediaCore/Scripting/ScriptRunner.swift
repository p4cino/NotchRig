import Foundation

/// Runs AppleScript in a child process.
///
/// `NSAppleScript` would have to run on the main thread and freeze the interface for as long as
/// the player takes to answer. A child process can also be terminated.
public enum ScriptRunner {
  private static let executable = URL(fileURLWithPath: "/usr/bin/osascript")

  public static func run(_ script: PlayerScript) async throws -> String {
    let result = try await Subprocess.run(
      executable: executable,
      // `--` keeps an argument that starts with a hyphen from being read as an option.
      arguments: ["-e", script.source, "--"] + script.arguments
    )
    guard result.status == 0 else { throw error(from: result.errorOutput) }
    return result.output.hasSuffix("\n") ? String(result.output.dropLast()) : result.output
  }

  /// `osascript` ends its message with the error number in parentheses.
  public static func error(from message: String) -> MediaError {
    let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
    if message.hasSuffix("(\(PlayerScript.notPermittedError))") {
      return .accessDenied
    }
    if message.hasSuffix("(\(PlayerScript.notRunningError))") {
      return .playerNotRunning
    }
    return .commandFailed(message)
  }
}
