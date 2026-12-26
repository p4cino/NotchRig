import Foundation

/// One program invocation: an executable and an argument array. There is no way to express a
/// shell command line, so text from a ticket cannot become a second command.
public struct ProcessCommand: Hashable, Sendable {
  /// Well below the 1 MB that macOS allows for arguments and environment together.
  public static let maximumArgumentBytes = 512 * 1024

  public let executable: URL
  public let arguments: [String]
  public let directory: URL?
  /// The complete environment. Nothing is inherited implicitly.
  public let environment: [String: String]

  public init(
    executable: URL,
    arguments: [String],
    directory: URL? = nil,
    environment: [String: String]
  ) {
    self.executable = executable
    self.arguments = arguments
    self.directory = directory
    self.environment = environment
  }

  /// Refuses values the kernel would misread. A NUL byte silently ends an argument.
  func validate() throws(ProcessError) {
    let executablePath = executable.path(percentEncoded: false)
    guard executable.isFileURL, executablePath.hasPrefix("/"), !executablePath.utf8.contains(0)
    else {
      throw .invalidCommand("The executable must be an absolute path.")
    }
    if let directory {
      let directoryPath = directory.path(percentEncoded: false)
      guard directory.isFileURL, directoryPath.hasPrefix("/"), !directoryPath.utf8.contains(0)
      else {
        throw .invalidCommand("The working directory must be an absolute path.")
      }
    }
    guard !arguments.contains(where: { $0.utf8.contains(0) }) else {
      throw .invalidCommand("An argument contains a NUL byte.")
    }
    guard
      environment.allSatisfy({ key, value in
        !key.isEmpty && !key.contains("=") && !key.utf8.contains(0) && !value.utf8.contains(0)
      })
    else {
      throw .invalidCommand("An environment variable is not valid.")
    }
    guard arguments.reduce(0, { $0 + $1.utf8.count + 1 }) <= Self.maximumArgumentBytes else {
      throw .invalidCommand("The arguments are too long.")
    }
  }
}

public enum ProcessError: UserFacingError, Hashable, Sendable {
  case invalidCommand(String)
  case executableNotFound(String)
  case launchFailed(String)
  /// The program ran and reported a failure. `message` is the end of its error output.
  case failed(program: String, status: Int32, message: String)

  public var description: String {
    switch self {
    case .invalidCommand(let reason): reason
    case .executableNotFound(let name):
      "“\(name)” was not found. Install it, or add its folder in Settings."
    case .launchFailed(let reason): reason
    case .failed(let program, let status, let message):
      message.isEmpty ? "\(program) failed with status \(status)." : "\(program): \(message)"
    }
  }
}

public enum ProcessEvent: Hashable, Sendable {
  /// A line of standard output, without its terminator.
  case outputLine(String)
  case errorLine(String)
  /// Always the last event.
  case exited(status: Int32)
}

public struct ProcessResult: Hashable, Sendable {
  public let status: Int32
  public let output: String
  public let errorOutput: String

  public init(status: Int32, output: String, errorOutput: String = "") {
    self.status = status
    self.output = output
    self.errorOutput = errorOutput
  }
}

/// Launches programs. Replaceable in tests.
public protocol ProcessRunning: Sendable {
  /// Streams the program's output line by line.
  ///
  /// `input` is written to standard input, which closes when the sequence ends. Without it, the
  /// program reads end-of-file. Cancelling the consuming task terminates the program.
  func events(
    of command: ProcessCommand, input: AsyncStream<Data>?
  ) -> AsyncThrowingStream<ProcessEvent, any Error>
}

extension ProcessRunning {
  /// Waits for the program to exit and returns its output, whatever the exit status.
  public func result(of command: ProcessCommand) async throws -> ProcessResult {
    var output: [String] = []
    var errorOutput: [String] = []
    var status: Int32?
    for try await event in events(of: command, input: nil) {
      switch event {
      case .outputLine(let line): output.append(line)
      case .errorLine(let line): errorOutput.append(line)
      case .exited(let code): status = code
      }
    }
    try Task.checkCancellation()
    guard let status else { throw ProcessError.launchFailed("The program never reported an exit.") }
    return ProcessResult(
      status: status,
      output: output.joined(separator: "\n"),
      errorOutput: errorOutput.joined(separator: "\n")
    )
  }

  /// Like `result(of:)`, but throws `ProcessError.failed` unless the exit status is zero.
  @discardableResult
  public func output(of command: ProcessCommand) async throws -> String {
    let result = try await result(of: command)
    guard result.status == 0 else {
      let message = result.errorOutput.isEmpty ? result.output : result.errorOutput
      throw ProcessError.failed(
        program: command.executable.lastPathComponent,
        status: result.status,
        message: String(message.suffix(600)).sanitizedForDisplay
      )
    }
    return result.output
  }
}
