/// AppleScript source and the arguments passed to its `run` handler.
///
/// Values never become part of the source: they travel as arguments, so a track title cannot
/// inject code.
public struct PlayerScript: Hashable, Sendable {
  /// Separates the fields of a script's result. It does not occur in real metadata.
  public static let fieldSeparator: Character = "\u{1F}"
  /// Apple Event error "application isn't running".
  static let notRunningError = -600
  /// Apple Event error "not authorized to send Apple events".
  static let notPermittedError = -1743

  /// AppleScript integers have 30 bits, which is about 149 hours in milliseconds.
  private static let maximumSeek: Double = 500_000

  public let source: String
  public let arguments: [String]

  init(source: String, arguments: [String]) {
    self.source = source
    self.arguments = arguments
  }

  /// Runs `statements` against a player that is already running. The statements read `arguments`
  /// from `argv` and must be compile-time constants.
  ///
  /// The check matters because addressing an application would otherwise launch it.
  public init(
    telling bundleIdentifier: String,
    to statements: StaticString,
    arguments: [String] = []
  ) {
    precondition(
      !bundleIdentifier.isEmpty
        && bundleIdentifier.allSatisfy {
          $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_")
        },
      "Invalid bundle identifier: \(bundleIdentifier)"
    )
    let source = """
      on run argv
        if application id "\(bundleIdentifier)" is not running then
          error "The player is not running." number \(Self.notRunningError)
        end if
        with timeout of 5 seconds
          tell application id "\(bundleIdentifier)"
            \(statements)
          end tell
        end timeout
      end run
      """
    self.init(source: source, arguments: arguments)
  }

  /// Sets the position in whole milliseconds, because AppleScript reads and writes fractions
  /// with the decimal separator of the user's region.
  public static func seek(to elapsed: Double, in bundleIdentifier: String) -> Self {
    let milliseconds = elapsed.isFinite ? Int(min(max(0, elapsed), maximumSeek) * 1000) : 0
    return Self(
      telling: bundleIdentifier,
      to: "set player position to ((item 1 of argv) as integer) / 1000",
      arguments: [String(milliseconds)]
    )
  }
}
