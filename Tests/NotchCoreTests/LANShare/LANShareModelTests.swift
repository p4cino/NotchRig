import Foundation
import NotchPluginSDK
import Synchronization
import Testing

@testable import PluginLANShare

/// Thread-safe address provider that records how many times discovery ran.
final class LANShareSafeAddressProvider: LANShareAddressProvider, Sendable {
  private struct State: Sendable {
    var addresses: [LANShareAddress]
    var queryCount = 0
  }

  private let state: Mutex<State>

  init(_ addresses: [LANShareAddress]) {
    self.state = Mutex(State(addresses: addresses))
  }

  var queryCount: Int {
    state.withLock { $0.queryCount }
  }

  func availableAddresses() -> [LANShareAddress] {
    state.withLock {
      $0.queryCount += 1
      return $0.addresses
    }
  }
}

struct LANShareFakeQRRenderer: LANShareQRRenderer {
  let pngData: Data?
  func renderPNG(for text: String) -> Data? { pngData }
}

@MainActor
final class LANShareManualClock {
  private struct Sleeper {
    let deadline: Date
    let continuation: CheckedContinuation<Void, any Error>
  }

  private(set) var now = Date(timeIntervalSinceReferenceDate: 1_000)
  private var sleepers: [UUID: Sleeper] = [:]

  var sleeperCount: Int { sleepers.count }

  var clock: LANShareClock {
    LANShareClock(
      now: {
        // LANShareManualClock is only used on @MainActor in tests.
        MainActor.assumeIsolated { self.now }
      },
      sleep: { duration in
        try await self.sleep(duration)
      }
    )
  }

  func advance(seconds: TimeInterval) async {
    await settle()
    now = now.addingTimeInterval(seconds)
    let readyIDs = sleepers.compactMap { id, sleeper in
      sleeper.deadline <= now ? id : nil
    }
    for id in readyIDs {
      sleepers.removeValue(forKey: id)?.continuation.resume()
    }
    await settle()
  }

  private func sleep(_ duration: Duration) async throws {
    let components = duration.components
    let seconds = Double(components.seconds) + Double(components.attoseconds) / 1e18
    let id = UUID()
    let deadline = now.addingTimeInterval(seconds)
    try await withTaskCancellationHandler {
      try Task.checkCancellation()
      try await withCheckedThrowingContinuation {
        sleepers[id] = Sleeper(deadline: deadline, continuation: $0)
      }
    } onCancel: {
      Task { @MainActor in
        self.sleepers.removeValue(forKey: id)?.continuation.resume(throwing: CancellationError())
      }
    }
  }
}

@MainActor
@Suite("LANShareModel and Lifecycle")
struct LANShareModelTests {
  private let testToken = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijk012345"

  private struct Harness {
    let host: LANShareRecordingHost
    let store: InMemoryStore
    let context: PluginContext
    let server: LANShareFakeServer
    let addresses: LANShareSafeAddressProvider
    let clock: LANShareManualClock
    let model: LANShareModel
    let plugin: LANSharePlugin
    let copiedTexts: () -> [String]
  }

  private func makeHarness(
    addresses: [LANShareAddress] = [
      LANShareAddress(interfaceName: "en0", ipAddress: "192.168.1.42")
    ]
  ) -> Harness {
    let host = LANShareRecordingHost()
    let store = InMemoryStore()
    let context = PluginContext(manifest: LANSharePlugin.manifest, host: host, store: store)
    let server = LANShareFakeServer()
    let addressProvider = LANShareSafeAddressProvider(addresses)
    let clock = LANShareManualClock()
    var copied: [String] = []
    let token = testToken

    let currentToken = token
    let services = LANShareServices(
      serverFactory: { server },
      addressProvider: addressProvider,
      qrRenderer: LANShareFakeQRRenderer(pngData: Data([0x89, 0x50, 0x4E, 0x47])),
      fileOpener: SystemLANShareFileOpener(),
      tokenGenerator: { currentToken },
      clock: clock.clock,
      copyToClipboard: { copied.append($0) }
    )
    let plugin = LANSharePlugin(services: services)
    plugin.start(context: context)
    let model = plugin.model!
    return Harness(
      host: host,
      store: store,
      context: context,
      server: server,
      addresses: addressProvider,
      clock: clock,
      model: model,
      plugin: plugin,
      copiedTexts: { copied }
    )
  }

  @Test("Manifest and FileDropOffer match issue #40 requirements")
  func manifestAndDropOffer() {
    let manifest = LANSharePlugin.manifest
    #expect(manifest.permissions == [.localNetwork])
    #expect(!manifest.isEnabledByDefault)

    let harness = makeHarness()
    let offer = harness.plugin.fileDropOffer
    #expect(offer.title == "LAN Share")
    #expect(offer.systemImage == "qrcode")
    #expect(offer.accepted == .anything)
    #expect(offer.maximumFileCount == 1)
    #expect(offer.requiresChooser)
  }

  @Test(
    "start() binds zero sockets, creates zero timers, queries zero addresses, publishes nothing")
  func startIsCompletelyIdle() {
    let harness = makeHarness()
    #expect(harness.server.startCalls.isEmpty)
    #expect(!harness.server.isRunning)
    #expect(harness.addresses.queryCount == 0)
    #expect(harness.clock.sleeperCount == 0)
    #expect(harness.host.publishedActivities.isEmpty)
    #expect(harness.host.commands.isEmpty)
    #expect(harness.model.state == .idle)
  }

  @Test(
    "Dropping a regular file starts server, publishes Live Activity on ready, and copies URL only on button press"
  )
  func dropReadyAndManualCopy() async throws {
    let folder = try TemporaryFolder()
    let fileURL = try folder.file("notes.txt", "hello world")
    let harness = makeHarness()

    harness.plugin.receiveDroppedFiles([fileURL])
    #expect(harness.server.startCalls.count == 1)
    let config = try #require(harness.server.startCalls.first)
    #expect(config.bindAddress == "192.168.1.42")
    #expect(config.token == testToken)
    #expect(config.byteCount == 11)
    #expect(!config.fileHandle.isClosed)
    // Not yet published before .ready arrives.
    #expect(harness.host.publishedActivities.isEmpty)
    #expect(harness.copiedTexts().isEmpty)

    harness.server.emit(.ready(sessionID: config.sessionID, port: 54321))
    guard case .sharing(let session, let url, let qrData, let count) = harness.model.state else {
      Issue.record("Expected .sharing state")
      return
    }
    #expect(session.displayName == "notes.txt")
    #expect(url.absoluteString == "http://192.168.1.42:54321/download/\(testToken)")
    #expect(qrData != nil)
    #expect(count == 0)
    #expect(harness.host.publishedActivities[LANShareModel.activityKey] != nil)
    #expect(harness.host.commands.contains { $0.key == LANShareModel.stopCommandKey })
    // Clipboard must never be auto-clobbered.
    #expect(harness.copiedTexts().isEmpty)

    harness.model.copyURL()
    #expect(harness.copiedTexts() == ["http://192.168.1.42:54321/download/\(testToken)"])
    #expect(harness.model.didCopyURL)
  }

  @Test(
    "Single-download expiry stops server on first completed GET and ignores multi-download when disabled"
  )
  func singleDownloadExpiry() async throws {
    let folder = try TemporaryFolder()
    let fileURL = try folder.file("archive.zip", "payload")
    let harness = makeHarness()

    harness.plugin.receiveDroppedFiles([fileURL])
    let config = try #require(harness.server.startCalls.first)
    harness.server.emit(.ready(sessionID: config.sessionID, port: 50001))

    // Completed GET triggers immediate shutdown when default toggle is ON.
    harness.server.emit(.downloadCompleted(sessionID: config.sessionID))
    #expect(harness.model.state == .idle)
    #expect(!harness.server.isRunning)
    #expect(config.fileHandle.isClosed)
    #expect(harness.host.publishedActivities.isEmpty)
    #expect(harness.host.commands.isEmpty)

    // With single-download expiry OFF, server stays alive and counts downloads.
    harness.model.setExpireAfterSingleDownload(false)
    harness.plugin.receiveDroppedFiles([fileURL])
    let config2 = try #require(harness.server.startCalls.last)
    harness.server.emit(.ready(sessionID: config2.sessionID, port: 50002))
    harness.server.emit(.downloadCompleted(sessionID: config2.sessionID))
    guard case .sharing(_, _, _, let count) = harness.model.state else {
      Issue.record("Expected server to remain sharing when single-download expiry is OFF")
      return
    }
    #expect(count == 1)
    #expect(harness.server.isRunning)
    #expect(!config2.fileHandle.isClosed)
  }

  @Test("Timeout expiry shuts down server cleanly at deadline using manual clock")
  func timeoutExpiryWithManualClock() async throws {
    let folder = try TemporaryFolder()
    let fileURL = try folder.file("doc.pdf", "pdfdata")
    let harness = makeHarness()

    harness.plugin.receiveDroppedFiles([fileURL])
    let config = try #require(harness.server.startCalls.first)
    harness.server.emit(.ready(sessionID: config.sessionID, port: 51000))

    await harness.clock.advance(seconds: 299)
    #expect(harness.model.isActive)
    #expect(harness.server.isRunning)

    await harness.clock.advance(seconds: 1)
    #expect(harness.model.state == .idle)
    #expect(!harness.server.isRunning)
    #expect(config.fileHandle.isClosed)
    #expect(harness.host.publishedActivities.isEmpty)
    #expect(harness.host.commands.isEmpty)
  }

  @Test("Replacing share and stop() clean up synchronously and drop late callbacks")
  func replaceAndStopCleanup() async throws {
    let folder = try TemporaryFolder()
    let file1 = try folder.file("one.txt", "111")
    let file2 = try folder.file("two.txt", "222")
    let harness = makeHarness()

    harness.plugin.receiveDroppedFiles([file1])
    let config1 = try #require(harness.server.startCalls.first)
    let oldHandler = harness.server.lastEventHandler

    // Replace active session before first .ready even arrives.
    harness.plugin.receiveDroppedFiles([file2])
    let config2 = try #require(harness.server.startCalls.last)
    #expect(config1.fileHandle.isClosed)
    #expect(!config2.fileHandle.isClosed)

    // Late .ready / .downloadCompleted from old session must be ignored.
    oldHandler?(.ready(sessionID: config1.sessionID, port: 44444))
    oldHandler?(.downloadCompleted(sessionID: config1.sessionID))
    guard case .starting(let session2) = harness.model.state else {
      Issue.record("Expected session 2 to remain in .starting")
      return
    }
    #expect(session2.sessionID == config2.sessionID)

    // stop() cleans up synchronously and drops late callbacks.
    harness.plugin.stop()
    #expect(!harness.server.isRunning)
    #expect(config2.fileHandle.isClosed)
    #expect(harness.host.publishedActivities.isEmpty)
    #expect(harness.host.commands.isEmpty)
    #expect(harness.model.state == .idle)

    harness.server.emit(.ready(sessionID: config2.sessionID, port: 55555))
    harness.server.emit(.listenerFailed(sessionID: config2.sessionID, reason: "late"))
    #expect(harness.model.state == .idle)
    #expect(harness.host.publishedActivities.isEmpty)
  }

  @Test("Rejects invalid drops, missing LAN address, and closes handle when server.start throws")
  func failurePaths() throws {
    let folder = try TemporaryFolder()
    let fileURL = try folder.file("ok.txt", "data")
    let secondURL = try folder.file("other.txt", "data2")
    let harness = makeHarness(addresses: [])

    // Multiple files rejected.
    harness.plugin.receiveDroppedFiles([fileURL, secondURL])
    #expect(harness.server.startCalls.isEmpty)
    #expect(harness.model.notice != nil)

    // No LAN address -> no server started.
    harness.plugin.receiveDroppedFiles([fileURL])
    #expect(harness.server.startCalls.isEmpty)

    // server.start throws -> model stays idle and file handle is closed.
    struct LANShareTestStartError: Error {}
    let harness2 = makeHarness()
    harness2.server.startError = LANShareTestStartError()
    harness2.plugin.receiveDroppedFiles([fileURL])
    let attempted = try #require(harness2.server.startCalls.first)
    #expect(attempted.fileHandle.isClosed)
    #expect(harness2.model.state == .idle)
    #expect(harness2.host.publishedActivities.isEmpty)

    // Out-of-range timeout preferences are clamped to 1...60.
    harness2.model.setTimeoutMinutes(0)
    #expect(harness2.model.preferences.timeoutMinutes == 1)
    harness2.model.setTimeoutMinutes(999)
    #expect(harness2.model.preferences.timeoutMinutes == 60)
  }

  @Test("Invalid drop while sharing keeps active session running")
  func invalidDropDoesNotKillActiveSession() throws {
    let folder = try TemporaryFolder()
    let fileURL = try folder.file("active.txt", "hello")
    let harness = makeHarness()

    harness.plugin.receiveDroppedFiles([fileURL])
    let config = try #require(harness.server.startCalls.first)
    harness.server.emit(.ready(sessionID: config.sessionID, port: 52000))

    harness.plugin.receiveDroppedFiles([folder.url])
    #expect(harness.model.isActive)
    #expect(harness.server.isRunning)
    #expect(!config.fileHandle.isClosed)
    #expect(harness.model.notice != nil)
  }
}
