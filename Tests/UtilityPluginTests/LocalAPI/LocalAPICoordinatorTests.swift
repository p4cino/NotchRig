import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginLocalAPI

@Suite("LocalAPICoordinator")
@MainActor
struct LocalAPICoordinatorTests {
  @Test func publishesAndCapsAtSixteenConcurrentActivities() throws {
    let clock = TestClock()
    let fakeServer = FakeLocalAPIServer()
    let hub = NotchRig(store: InMemoryStore())
    try hub.plugins.register(LocalAPIPlugin.self) {
      LocalAPIPlugin(
        socketPathProvider: { "/tmp/nh-fake.sock" },
        serverFactory: { _ in fakeServer },
        clock: clock.apiClock
      )
    }
    hub.plugins.setEnabled(true, for: LocalAPIPlugin.manifest.id)

    let plugin = try #require(
      hub.plugins.activePlugin(LocalAPIPlugin.manifest.id) as? LocalAPIPlugin
    )
    let coordinator = try #require(plugin.coordinator)
    #expect(coordinator.serverStatus == .listening(path: "/tmp/nh-fake.sock"))
    #expect(fakeServer.startCount == 1)

    for index in 1...LocalAPIProtocol.maxActiveActivities {
      let response = coordinator.handle(
        .publish(
          LocalPublishRequest(
            key: "job-\(index)",
            title: "Job \(index)",
            kind: .progress,
            value: Double(index) / 20.0
          )
        )
      )
      #expect(response.status == .ok)
    }
    #expect(coordinator.activities.count == LocalAPIProtocol.maxActiveActivities)

    // Updating an existing key still succeeds at the cap.
    let updateResponse = coordinator.handle(
      .publish(
        LocalPublishRequest(
          key: "job-1",
          title: "Job 1 updated",
          kind: .text,
          text: "Done",
          priority: .timeSensitive
        )
      )
    )
    #expect(updateResponse.status == .ok)
    #expect(coordinator.activities.count == LocalAPIProtocol.maxActiveActivities)

    // Adding a 17th unique key is refused without evicting existing activities.
    let overflowResponse = coordinator.handle(
      .publish(
        LocalPublishRequest(
          key: "job-17",
          title: "Overflow",
          kind: .elapsed
        )
      )
    )
    #expect(overflowResponse.status == .error)
    #expect(coordinator.activities.count == LocalAPIProtocol.maxActiveActivities)
  }

  @Test func usesAtMostOneSleepingTaskForTTLExpiry() async throws {
    let clock = TestClock()
    let fakeServer = FakeLocalAPIServer()
    let hub = NotchRig(store: InMemoryStore())
    try hub.plugins.register(LocalAPIPlugin.self) {
      LocalAPIPlugin(
        socketPathProvider: { "/tmp/nh-ttl.sock" },
        serverFactory: { _ in fakeServer },
        clock: clock.apiClock
      )
    }
    hub.plugins.setEnabled(true, for: LocalAPIPlugin.manifest.id)
    let plugin = try #require(
      hub.plugins.activePlugin(LocalAPIPlugin.manifest.id) as? LocalAPIPlugin
    )
    let coordinator = try #require(plugin.coordinator)

    // Zero sleepers when idle.
    await settle()
    #expect(clock.sleeperCount == 0)

    let start = clock.now
    _ = coordinator.handle(
      .publish(LocalPublishRequest(key: "a", title: "A", kind: .text, text: "1", ttlSeconds: 30))
    )
    _ = coordinator.handle(
      .publish(LocalPublishRequest(key: "b", title: "B", kind: .text, text: "2", ttlSeconds: 10))
    )
    _ = coordinator.handle(
      .publish(LocalPublishRequest(key: "c", title: "C", kind: .text, text: "3", ttlSeconds: 60))
    )
    _ = coordinator.handle(
      .publish(LocalPublishRequest(key: "forever", title: "Forever", kind: .elapsed))
    )
    // Every publish replaces the sleeper, so only the earliest deadline (b) may be left, and the
    // deadline tells the final sleeper from one that is still being cancelled.
    #expect(await clock.wait { clock.pendingDeadlines == [start.addingTimeInterval(10)] })

    await clock.advance(by: 10)
    #expect(await clock.wait { clock.pendingDeadlines == [start.addingTimeInterval(30)] })
    #expect(coordinator.activities.map(\.key) == ["a", "c", "forever"])

    await clock.advance(by: 20)
    #expect(await clock.wait { clock.pendingDeadlines == [start.addingTimeInterval(60)] })
    #expect(coordinator.activities.map(\.key) == ["c", "forever"])

    // Ending the last TTL-bearing activity cancels the sleeping task immediately.
    #expect(coordinator.handle(.end(key: "c")).status == .ok)
    #expect(await clock.waitForSleepers(0))
    #expect(coordinator.activities.map(\.key) == ["forever"])
  }

  @Test func clearCommandAndStopTearDownSynchronously() async throws {
    let clock = TestClock()
    let fakeServer = FakeLocalAPIServer()
    let hub = NotchRig(store: InMemoryStore())
    try hub.plugins.register(LocalAPIPlugin.self) {
      LocalAPIPlugin(
        socketPathProvider: { "/tmp/nh-stop.sock" },
        serverFactory: { _ in fakeServer },
        clock: clock.apiClock
      )
    }
    hub.plugins.setEnabled(true, for: LocalAPIPlugin.manifest.id)
    let plugin = try #require(
      hub.plugins.activePlugin(LocalAPIPlugin.manifest.id) as? LocalAPIPlugin
    )
    let coordinator = try #require(plugin.coordinator)

    let start = clock.now
    _ = coordinator.handle(
      .publish(
        LocalPublishRequest(key: "one", title: "One", kind: .text, text: "1", ttlSeconds: 60))
    )
    _ = coordinator.handle(
      .publish(LocalPublishRequest(key: "two", title: "Two", kind: .elapsed))
    )
    #expect(await clock.wait { clock.pendingDeadlines == [start.addingTimeInterval(60)] })

    let commandID = ContributionID(
      plugin: LocalAPIPlugin.manifest.id,
      key: LocalAPICoordinator.clearCommandKey
    )
    #expect(hub.commands.perform(commandID))
    #expect(await clock.waitForSleepers(0))
    #expect(coordinator.activities.isEmpty)

    _ = coordinator.handle(
      .publish(
        LocalPublishRequest(key: "after", title: "After", kind: .text, text: "x", ttlSeconds: 30)
      )
    )
    #expect(await clock.wait { clock.pendingDeadlines == [start.addingTimeInterval(30)] })

    // Disabling the plugin runs stop() synchronously.
    hub.plugins.setEnabled(false, for: LocalAPIPlugin.manifest.id)
    #expect(await clock.waitForSleepers(0))
    #expect(fakeServer.stopCount == 1)
    #expect(coordinator.isStopped)
    #expect(coordinator.activities.isEmpty)
    #expect(coordinator.serverStatus == .stopped)
    #expect(hub.commands.perform(commandID) == false)
    #expect(coordinator.handle(.ping).status == .error)
  }

  @Test func surfacesServerStartFailureWithoutCrashing() throws {
    let fakeServer = FakeLocalAPIServer(startError: LocalAPISocketError.emptyPath)
    let hub = NotchRig(store: InMemoryStore())
    try hub.plugins.register(LocalAPIPlugin.self) {
      LocalAPIPlugin(
        socketPathProvider: { "" },
        serverFactory: { _ in fakeServer }
      )
    }
    hub.plugins.setEnabled(true, for: LocalAPIPlugin.manifest.id)
    let plugin = try #require(
      hub.plugins.activePlugin(LocalAPIPlugin.manifest.id) as? LocalAPIPlugin
    )
    let coordinator = try #require(plugin.coordinator)
    guard case .failed(let message) = coordinator.serverStatus else {
      Issue.record("Expected failed server status")
      return
    }
    #expect(!message.isEmpty)
    #expect(fakeServer.stopCount == 1)
  }
}

@MainActor
private final class FakeLocalAPIServer: LocalAPIServerControlling {
  private(set) var startCount = 0
  private(set) var stopCount = 0
  private let startError: (any Error)?

  init(startError: (any Error)? = nil) {
    self.startError = startError
  }

  func start(
    handler: @escaping @MainActor @Sendable (LocalAPIRequest) -> LocalAPIResponse
  ) throws {
    startCount += 1
    if let startError {
      throw startError
    }
    _ = handler
  }

  func stop() {
    stopCount += 1
  }
}

extension TestClock {
  fileprivate var apiClock: LocalAPIClock {
    LocalAPIClock(now: { self.now }, sleep: { try await self.sleep($0) })
  }
}
