import Foundation
import Testing

@testable import PluginLocalAPI

@Suite("LocalCLICommand")
struct LocalCLICommandTests {
  @Test func parsesHelpFlags() throws {
    #expect(try LocalCLICommand.parse(["--help"]) == .help)
    #expect(try LocalCLICommand.parse(["-h"]) == .help)
    #expect(try LocalCLICommand.parse(["publish", "--help"]) == .help)
  }

  @Test func parsesSimpleCommandsAndSocketOverride() throws {
    #expect(try LocalCLICommand.parse(["ping"]) == .request(socketPath: nil, request: .ping))
    #expect(
      try LocalCLICommand.parse(["--socket", "/tmp/a.sock", "list"])
        == .request(socketPath: "/tmp/a.sock", request: .list)
    )
    #expect(
      try LocalCLICommand.parse(["--socket=/tmp/b.sock", "clear"])
        == .request(socketPath: "/tmp/b.sock", request: .clear)
    )
    #expect(
      try LocalCLICommand.parse(["end", "build-1"])
        == .request(socketPath: nil, request: .end(key: "build-1"))
    )
  }

  @Test func parsesAllPublishKinds() throws {
    let text = try LocalCLICommand.parse([
      "publish", "--key", "deploy", "--title", "Deploy", "--icon", "shippingbox",
      "--text", "Rolling", "--priority", "ambient", "--ttl", "30",
    ])
    #expect(
      text
        == .request(
          socketPath: nil,
          request: .publish(
            LocalPublishRequest(
              key: "deploy",
              title: "Deploy",
              systemImage: "shippingbox",
              kind: .text,
              text: "Rolling",
              priority: .ambient,
              ttlSeconds: 30
            )
          )
        )
    )

    let progress = try LocalCLICommand.parse([
      "publish", "--key", "build", "--title", "Build", "--progress", "0.65",
    ])
    #expect(
      progress
        == .request(
          socketPath: nil,
          request: .publish(
            LocalPublishRequest(
              key: "build",
              title: "Build",
              systemImage: LocalAPIProtocol.defaultSystemImage,
              kind: .progress,
              value: 0.65,
              priority: .standard
            )
          )
        )
    )

    let countdown = try LocalCLICommand.parse([
      "publish", "--key", "cd", "--title", "Wait", "--countdown", "45",
      "--priority", "timeSensitive",
    ])
    #expect(
      countdown
        == .request(
          socketPath: nil,
          request: .publish(
            LocalPublishRequest(
              key: "cd",
              title: "Wait",
              systemImage: LocalAPIProtocol.defaultSystemImage,
              kind: .countdown,
              seconds: 45,
              priority: .timeSensitive
            )
          )
        )
    )

    let elapsed = try LocalCLICommand.parse([
      "publish", "--key", "el", "--title", "Watch", "--elapsed",
    ])
    #expect(
      elapsed
        == .request(
          socketPath: nil,
          request: .publish(
            LocalPublishRequest(
              key: "el",
              title: "Watch",
              systemImage: LocalAPIProtocol.defaultSystemImage,
              kind: .elapsed,
              priority: .standard
            )
          )
        )
    )
  }

  @Test func rejectsInvalidUsageAndCriticalPriority() {
    let invalidInvocations: [[String]] = [
      [],
      ["bogus"],
      ["ping", "extra"],
      ["end"],
      ["end", "a", "b"],
      ["--socket"],
      ["--socket", ""],
      ["--socket", "/tmp/a", "--socket", "/tmp/b", "ping"],
      ["publish", "--key", "k", "--title", "t"],
      ["publish", "--key", "k", "--title", "t", "--text", "a", "--elapsed"],
      ["publish", "--title", "t", "--elapsed"],
      ["publish", "--key", "k", "--elapsed"],
      ["publish", "--key", "k", "--title", "t", "--progress", "1.5"],
      ["publish", "--key", "k", "--title", "t", "--countdown", "0"],
      ["publish", "--key", "k", "--title", "t", "--ttl", "0"],
      ["publish", "--key", "k", "--title", "t", "--ttl", "90000"],
      ["publish", "--key", "k", "--title", "t", "--elapsed", "--priority", "critical"],
      ["publish", "--key", "k", "--title", "t", "--elapsed", "--unknown"],
      ["publish", "--key", "bad key", "--title", "t", "--elapsed"],
      ["publish", "--key", "k", "--title", "t", "--icon", "bad/icon", "--elapsed"],
    ]

    for invocation in invalidInvocations {
      #expect(throws: (any Error).self, "Expected failure for \(invocation)") {
        _ = try LocalCLICommand.parse(invocation)
      }
    }
  }
}
