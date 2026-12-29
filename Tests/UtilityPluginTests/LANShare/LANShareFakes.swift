import Foundation
import NotchPluginSDK

@testable import PluginLANShare

@MainActor
final class LANShareRecordingHost: PluginHost {
  var publishedActivities: [String: LiveActivity] = [:]
  var endedActivityKeys: [String] = []
  var commands: [PluginCommand] = []

  func publish(_ activity: LiveActivity, from plugin: PluginID) {
    publishedActivities[activity.key] = activity
  }

  func endActivity(key: String, from plugin: PluginID) {
    publishedActivities.removeValue(forKey: key)
    endedActivityKeys.append(key)
  }

  func setCommands(_ commands: [PluginCommand], from plugin: PluginID) {
    self.commands = commands
  }
}

@MainActor
final class LANShareFakeServer: LANShareServer {
  private(set) var startCalls: [LANShareServerSessionConfig] = []
  private(set) var stopCallCount = 0
  private(set) var isRunning = false
  var startError: (any Error)?
  var lastEventHandler: (@MainActor @Sendable (LANShareServerEvent) -> Void)?

  func start(
    config: LANShareServerSessionConfig,
    onEvent: @escaping @MainActor @Sendable (LANShareServerEvent) -> Void
  ) throws {
    startCalls.append(config)
    if let startError {
      throw startError
    }
    isRunning = true
    lastEventHandler = onEvent
  }

  func stop() {
    stopCallCount += 1
    isRunning = false
  }

  func emit(_ event: LANShareServerEvent) {
    lastEventHandler?(event)
  }
}

struct LANShareFakeAddressProvider: LANShareAddressProvider {
  let addresses: [LANShareAddress]

  init(_ addresses: [LANShareAddress]) {
    self.addresses = addresses
  }

  func availableAddresses() -> [LANShareAddress] {
    addresses
  }
}
