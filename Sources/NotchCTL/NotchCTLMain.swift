import Foundation
import PluginLocalAPI

@main
struct NotchCTLMain {
  static func main() {
    let arguments = Array(CommandLine.arguments.dropFirst())
    let command: LocalCLICommand
    do {
      command = try LocalCLICommand.parse(arguments)
    } catch {
      write(
        "error: \(error.localizedDescription)\n\n\(LocalCLICommand.usageText)\n",
        to: .standardError
      )
      exit(2)
    }

    switch command {
    case .help:
      write("\(LocalCLICommand.usageText)\n", to: .standardOutput)
      exit(0)

    case .request(let socketPath, let request):
      let targetPath = socketPath ?? LocalAPISocketPath.defaultPath()
      do {
        let response = try LocalAPISocketClient.send(request, to: targetPath)
        guard response.status == .ok else {
          write(
            "error: \(response.message ?? "Request failed.")\n",
            to: .standardError
          )
          exit(1)
        }
        write("\(format(response, for: request))\n", to: .standardOutput)
        exit(0)
      } catch {
        write("error: \(error.localizedDescription)\n", to: .standardError)
        exit(1)
      }
    }
  }

  private static func format(_ response: LocalAPIResponse, for request: LocalAPIRequest) -> String {
    switch request {
    case .ping:
      if let version = response.version {
        return "ok (protocol v\(version))"
      }
      return "ok"

    case .list:
      let activities = response.activities ?? []
      guard !activities.isEmpty else {
        return "No active script activities."
      }
      return activities.map { activity in
        let summary =
          switch activity.kind {
          case .text:
            activity.text ?? ""
          case .progress:
            "\(Int(((activity.value ?? 0) * 100).rounded()))%"
          case .countdown:
            "countdown"
          case .elapsed:
            "elapsed"
          }
        return
          "\(activity.key)\t\(activity.kind.rawValue)\t\(activity.priority.rawValue)\t\(activity.title)\t\(summary)"
      }.joined(separator: "\n")

    case .publish, .end, .clear:
      return "ok"
    }
  }

  private static func write(_ text: String, to handle: FileHandle) {
    handle.write(Data(text.utf8))
  }
}
