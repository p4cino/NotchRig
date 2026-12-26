import Foundation

/// Turns what `osascript` printed on its error output into a `BrowserScriptFailure`. Pure.
///
/// Only the error number is read. The message is never shown or logged: it can quote the script.
enum OsascriptDiagnostics {
  static func failure(fromErrorOutput text: String) -> BrowserScriptFailure {
    let code = errorCode(in: text)
    // The same number means "can't get window 1" at run time and "can't get application id" at
    // compile time; only the latter is reported as a syntax error.
    if code == -1728, text.contains("syntax error") {
      return .notInstalled
    }
    switch code {
    case -1743: return .notAuthorized
    case -600, -609: return .notRunning
    case -1712: return .timedOut
    default: return .failed(code: code)
    }
  }

  /// The last number in parentheses, such as `(-1743)`.
  static func errorCode(in text: String) -> Int? {
    text.matches(of: /\((-?\d+)\)/).last.flatMap { Int($0.output.1) }
  }
}
