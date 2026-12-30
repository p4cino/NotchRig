import Foundation

/// Parsed invocation of `notchctl`.
public enum LocalCLICommand: Equatable, Sendable {
  case help
  case request(socketPath: String?, request: LocalAPIRequest)

  /// Usage text printed for `--help` and usage errors (exit code 2).
  public static let usageText = """
    Usage:
      notchctl [--socket <path>] ping
      notchctl [--socket <path>] list
      notchctl [--socket <path>] clear
      notchctl [--socket <path>] end <key>
      notchctl [--socket <path>] publish --key <k> --title <t> [--icon <sym>]
               (--text <str> | --progress <0..1> | --countdown <sec> | --elapsed)
               [--priority <ambient|standard|timeSensitive>] [--ttl <sec>]
      notchctl --help

    Options:
      --socket <path>      Override socket path (defaults to NOTCH_API_SOCKET or
                           ~/Library/Application Support/NotchRig/api.sock).
      --key <k>            Activity identifier ([A-Za-z0-9][A-Za-z0-9._-]*, max 64 chars).
      --title <t>          Display title (max 80 chars).
      --icon <sym>         SF Symbol name (default: terminal).
      --text <str>         Static text value (max 120 chars).
      --progress <0..1>    Completion fraction between 0 and 1.
      --countdown <sec>    Countdown duration in seconds (0 < sec <= 86400).
      --elapsed            Elapsed timer counting up from now.
      --priority <level>   ambient, standard (default), or timeSensitive.
      --ttl <sec>          Auto-expire after 1..86400 seconds.
      -h, --help           Show this help text.
    """

  /// Parses CLI arguments (excluding `argv[0]`).
  public static func parse(_ arguments: [String]) throws -> LocalCLICommand {
    var socketPath: String?
    var index = 0

    while index < arguments.count {
      let arg = arguments[index]
      if arg == "--help" || arg == "-h" {
        return .help
      }
      if arg == "--socket" {
        guard socketPath == nil else {
          throw LocalCLIError.duplicateOption("--socket")
        }
        socketPath = try requireValue(in: arguments, after: &index, option: "--socket")
        guard !socketPath!.isEmpty else {
          throw LocalCLIError.invalidValue(option: "--socket", reason: "must not be empty")
        }
        index += 1
        continue
      }
      if arg.hasPrefix("--socket=") {
        guard socketPath == nil else {
          throw LocalCLIError.duplicateOption("--socket")
        }
        let value = String(arg.dropFirst("--socket=".count))
        guard !value.isEmpty else {
          throw LocalCLIError.invalidValue(option: "--socket", reason: "must not be empty")
        }
        socketPath = value
        index += 1
        continue
      }
      break
    }

    guard index < arguments.count else {
      throw LocalCLIError.missingCommand
    }

    let subcommand = arguments[index]
    let remaining = Array(arguments[(index + 1)...])

    if remaining.contains("--help") || remaining.contains("-h") {
      return .help
    }

    let request: LocalAPIRequest
    switch subcommand {
    case "ping":
      guard remaining.isEmpty else {
        throw LocalCLIError.unexpectedArguments(remaining)
      }
      request = .ping

    case "list":
      guard remaining.isEmpty else {
        throw LocalCLIError.unexpectedArguments(remaining)
      }
      request = .list

    case "clear":
      guard remaining.isEmpty else {
        throw LocalCLIError.unexpectedArguments(remaining)
      }
      request = .clear

    case "end":
      guard remaining.count == 1 else {
        if remaining.isEmpty {
          throw LocalCLIError.missingArgument("key")
        }
        throw LocalCLIError.unexpectedArguments(Array(remaining.dropFirst()))
      }
      request = .end(key: remaining[0])

    case "publish":
      request = try parsePublish(remaining)

    default:
      throw LocalCLIError.unknownCommand(subcommand)
    }

    let validated = try request.validated()
    return .request(socketPath: socketPath, request: validated)
  }

  private static func parsePublish(_ arguments: [String]) throws -> LocalAPIRequest {
    var key: String?
    var title: String?
    var systemImage: String?
    var kind: LocalActivityKind?
    var text: String?
    var value: Double?
    var seconds: Double?
    var priority: LocalActivityPriority?
    var ttlSeconds: Int?

    var index = 0
    while index < arguments.count {
      let arg = arguments[index]
      switch arg {
      case "--key":
        guard key == nil else { throw LocalCLIError.duplicateOption("--key") }
        key = try requireValue(in: arguments, after: &index, option: "--key")

      case "--title":
        guard title == nil else { throw LocalCLIError.duplicateOption("--title") }
        title = try requireValue(in: arguments, after: &index, option: "--title")

      case "--icon":
        guard systemImage == nil else { throw LocalCLIError.duplicateOption("--icon") }
        systemImage = try requireValue(in: arguments, after: &index, option: "--icon")

      case "--text":
        guard kind == nil else { throw LocalCLIError.conflictingContentFlags }
        kind = .text
        text = try requireValue(in: arguments, after: &index, option: "--text")

      case "--progress":
        guard kind == nil else { throw LocalCLIError.conflictingContentFlags }
        let raw = try requireValue(in: arguments, after: &index, option: "--progress")
        guard let parsed = Double(raw), parsed.isFinite,
          LocalAPIProtocol.progressRange.contains(parsed)
        else {
          throw LocalCLIError.invalidValue(
            option: "--progress",
            reason: "expected a number between 0 and 1"
          )
        }
        kind = .progress
        value = parsed

      case "--countdown":
        guard kind == nil else { throw LocalCLIError.conflictingContentFlags }
        let raw = try requireValue(in: arguments, after: &index, option: "--countdown")
        guard
          let parsed = Double(raw),
          parsed.isFinite,
          parsed > 0,
          parsed <= LocalAPIProtocol.maxCountdownSeconds
        else {
          throw LocalCLIError.invalidValue(
            option: "--countdown",
            reason: "expected seconds in (0, \(Int(LocalAPIProtocol.maxCountdownSeconds))]"
          )
        }
        kind = .countdown
        seconds = parsed

      case "--elapsed":
        guard kind == nil else { throw LocalCLIError.conflictingContentFlags }
        kind = .elapsed

      case "--priority":
        guard priority == nil else { throw LocalCLIError.duplicateOption("--priority") }
        let raw = try requireValue(in: arguments, after: &index, option: "--priority")
        guard let parsed = LocalActivityPriority(rawValue: raw) else {
          throw LocalCLIError.invalidValue(
            option: "--priority",
            reason: "expected ambient, standard, or timeSensitive"
          )
        }
        priority = parsed

      case "--ttl":
        guard ttlSeconds == nil else { throw LocalCLIError.duplicateOption("--ttl") }
        let raw = try requireValue(in: arguments, after: &index, option: "--ttl")
        guard let parsed = Int(raw), LocalAPIProtocol.ttlRange.contains(parsed) else {
          throw LocalCLIError.invalidValue(
            option: "--ttl",
            reason:
              "expected an integer in \(LocalAPIProtocol.ttlRange.lowerBound)...\(LocalAPIProtocol.ttlRange.upperBound)"
          )
        }
        ttlSeconds = parsed

      default:
        throw LocalCLIError.unknownOption(arg)
      }
      index += 1
    }

    guard let key else { throw LocalCLIError.missingOption("--key") }
    guard let title else { throw LocalCLIError.missingOption("--title") }
    guard let kind else { throw LocalCLIError.missingContentFlag }

    return .publish(
      LocalPublishRequest(
        key: key,
        title: title,
        systemImage: systemImage,
        kind: kind,
        text: text,
        value: value,
        seconds: seconds,
        priority: priority ?? .standard,
        ttlSeconds: ttlSeconds
      )
    )
  }

  private static func requireValue(
    in arguments: [String],
    after index: inout Int,
    option: String
  ) throws -> String {
    let valueIndex = index + 1
    guard valueIndex < arguments.count else {
      throw LocalCLIError.missingOptionValue(option)
    }
    index = valueIndex
    return arguments[valueIndex]
  }
}

/// Usage errors thrown by ``LocalCLICommand/parse(_:)``.
public enum LocalCLIError: Error, Equatable, LocalizedError, Sendable {
  case missingCommand
  case unknownCommand(String)
  case missingArgument(String)
  case unexpectedArguments([String])
  case unknownOption(String)
  case missingOption(String)
  case missingOptionValue(String)
  case duplicateOption(String)
  case conflictingContentFlags
  case missingContentFlag
  case invalidValue(option: String, reason: String)

  public var errorDescription: String? {
    switch self {
    case .missingCommand:
      "Missing command."
    case .unknownCommand(let command):
      "Unknown command '\(command)'."
    case .missingArgument(let name):
      "Missing required argument <\(name)>."
    case .unexpectedArguments(let args):
      "Unexpected argument(s): \(args.joined(separator: " "))."
    case .unknownOption(let option):
      "Unknown option '\(option)'."
    case .missingOption(let option):
      "Missing required option '\(option)'."
    case .missingOptionValue(let option):
      "Option '\(option)' requires a value."
    case .duplicateOption(let option):
      "Option '\(option)' was specified more than once."
    case .conflictingContentFlags:
      "Specify only one of --text, --progress, --countdown, or --elapsed."
    case .missingContentFlag:
      "publish requires one of --text, --progress, --countdown, or --elapsed."
    case .invalidValue(let option, let reason):
      "Invalid value for '\(option)': \(reason)."
    }
  }
}
