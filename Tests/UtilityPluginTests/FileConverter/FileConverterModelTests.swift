import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginFileConverter

@MainActor
struct FileConverterModelTests {
  private let store = InMemoryStore()
  private let hub: NotchRig
  private let clock = TestClock()
  private let imageEngine = FileConverterFakeImageEngine()
  private let mediaEngine = FileConverterFakeMediaEngine()
  private let docEngine = FileConverterFakeDocumentEngine()
  private let revealed = FileConverterRecordedURLs()
  private let id = FileConverterPlugin.manifest.id

  init() {
    hub = NotchRig(store: store)
  }

  private func makeWorkspace(in root: URL) -> LocalOutputWorkspace {
    LocalOutputWorkspace(baseDirectory: root)
  }

  private func makeTempRoot() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appending(component: "fc-model-test-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func makeFile(named name: String, in root: URL, contents: String = "sample") throws -> URL
  {
    let url = root.appending(component: name)
    try Data(contents.utf8).write(to: url)
    return url
  }

  private func register(
    workspace: LocalOutputWorkspace,
    image: FileConverterFakeImageEngine? = nil
  ) throws {
    let services = FileConverterServices(
      image: image ?? imageEngine,
      media: mediaEngine,
      document: docEngine,
      workspace: workspace,
      clock: ConverterClock(
        now: { [clock] in clock.now },
        sleep: { [clock] in try await clock.sleep($0) }
      ),
      reveal: { [revealed] in revealed.record($0) }
    )
    try hub.plugins.register(FileConverterPlugin.self) {
      FileConverterPlugin(services: services)
    }
    hub.plugins.setEnabled(true, for: id)
  }

  private func model() throws -> FileConverterModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? FileConverterPlugin)
    return try #require(plugin.model)
  }

  private var activities: [LiveActivity] { hub.activities.ranked.map(\.activity) }

  @Test func manifestIsOfflineZeroPermissionsAndDisabledByDefault() {
    let manifest = FileConverterPlugin.manifest
    #expect(manifest.id == PluginID("dev.notchrig.file-converter"))
    #expect(manifest.shortName == "Convert")
    #expect(!manifest.isEnabledByDefault)
    #expect(manifest.tabGroup == .files)
    #expect(manifest.permissions.isEmpty)
  }

  @Test func disabledPluginIsNeverInstantiated() async throws {
    let root = try makeTempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = makeWorkspace(in: root)
    defer { workspace.cleanup() }

    try register(workspace: workspace)
    hub.plugins.setEnabled(false, for: id)
    await settle()

    #expect(hub.plugins.activePlugin(id) == nil)
    #expect(workspace.currentSessionDirectory == nil)
    #expect(clock.sleeperCount == 0)
    #expect(activities.isEmpty)
  }

  @Test func startCreatesNoTempDirNoTaskAndNoActivity() async throws {
    let root = try makeTempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = makeWorkspace(in: root)
    defer { workspace.cleanup() }

    try register(workspace: workspace)
    await settle()
    let m = try model()

    #expect(workspace.currentSessionDirectory == nil)
    #expect(clock.sleeperCount == 0)
    #expect(activities.isEmpty)
    #expect(m.stagedInputs.isEmpty)
    #expect(m.outputs.isEmpty)
  }

  @Test func imageConversionProducesDraggableOutputAndAutoDismissesActivity() async throws {
    let root = try makeTempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = makeWorkspace(in: root)
    defer { workspace.cleanup() }
    let input = try makeFile(named: "photo.png", in: root)

    try register(workspace: workspace)
    await settle()
    let m = try model()

    m.receiveDroppedFiles([input])
    #expect(m.stagedInputs.count == 1)
    #expect(m.availableTargets == [.jpg, .heic, .webp])
    #expect(m.selectedTarget == .jpg)

    m.convert()
    await settle()

    #expect(imageEngine.calls.count == 1)
    #expect(m.stagedInputs.isEmpty)
    #expect(m.outputs.count == 1)
    let output = try #require(m.outputs.first)
    #expect(output.name == "photo.jpg")
    #expect(m.availableOutputURL(for: output.id) == output.url)

    m.reveal(output.id)
    #expect(revealed.urls == [output.url])

    #expect(activities.map(\.title) == ["Converted"])
    #expect(clock.sleeperCount == 1)
    await clock.advance(by: FileConverterModel.completedDisplaySeconds)
    #expect(activities.isEmpty)
  }

  @Test func mp3RequiresLocalFFmpegAndWorksWhenConfigured() async throws {
    let root = try makeTempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = makeWorkspace(in: root)
    defer { workspace.cleanup() }
    let input = try makeFile(named: "voice.m4a", in: root)

    try register(workspace: workspace)
    await settle()
    let m = try model()

    m.receiveDroppedFiles([input])
    #expect(m.availableTargets == [.mp3])
    #expect(m.selectedTarget == .mp3)

    m.convert()
    await settle()
    #expect(mediaEngine.calls.isEmpty)
    #expect(m.notice?.contains("ffmpeg") == true)

    let fakeFFmpeg = "/opt/homebrew/bin/ffmpeg"
    mediaEngine.addValidFFmpegPath(fakeFFmpeg)
    m.preferences.ffmpegPath = fakeFFmpeg
    m.convert()
    await settle()

    #expect(mediaEngine.calls.count == 1)
    #expect(mediaEngine.calls[0].ffmpegPath == fakeFFmpeg)
    #expect(m.outputs.first?.format == .mp3)
  }

  @Test func missingWebPEncoderIsReportedGracefully() async throws {
    let root = try makeTempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = makeWorkspace(in: root)
    defer { workspace.cleanup() }
    let input = try makeFile(named: "icon.png", in: root)
    let limitedImageEngine = FileConverterFakeImageEngine(supportedOutputFormats: [
      .png, .jpg, .heic,
    ])

    try register(workspace: workspace, image: limitedImageEngine)
    await settle()
    let m = try model()

    m.receiveDroppedFiles([input])
    m.selectTarget(.webp)
    #expect(m.notice?.contains("WebP") == true)
    m.convert()
    await settle()

    #expect(limitedImageEngine.calls.isEmpty)
    #expect(m.outputs.isEmpty)
  }

  @Test func partialBatchFailureKeepsSuccessfulOutputs() async throws {
    let root = try makeTempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = makeWorkspace(in: root)
    defer { workspace.cleanup() }
    let good = try makeFile(named: "good.txt", in: root)
    let bad = try makeFile(named: "locked.pdf", in: root)
    let goodPDF = try makeFile(named: "notes.pdf", in: root)

    docEngine.setError(ConversionError.lockedDocument("locked.pdf"), forFileName: "locked.pdf")

    try register(workspace: workspace)
    await settle()
    let m = try model()

    m.receiveDroppedFiles([bad, goodPDF])
    #expect(m.selectedTarget == .txt)
    m.convert()
    await settle()

    #expect(m.outputs.count == 1)
    #expect(m.outputs.first?.name == "notes.txt")
    #expect(m.notice?.contains("locked.pdf") == true)

    // Ensure doc conversion works for txt -> pdf as well.
    m.clear()
    m.receiveDroppedFiles([good])
    m.convert()
    await settle()
    #expect(m.outputs.first?.name == "good.pdf")
  }

  @Test func stopCancelsJobKillsMediaAndDeletesSessionDirectory() async throws {
    let root = try makeTempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = makeWorkspace(in: root)
    let input = try makeFile(named: "clip.mov", in: root)
    mediaEngine.setHold(true)

    try register(workspace: workspace)
    await settle()
    let m = try model()

    m.receiveDroppedFiles([input])
    m.selectTarget(.mp4)
    m.convert()
    await mediaEngine.waitUntilEntered()

    let sessionDir = try #require(workspace.currentSessionDirectory)
    #expect(FileManager.default.fileExists(atPath: sessionDir.path))
    #expect(m.activeJob != nil)

    hub.plugins.setEnabled(false, for: id)
    await settle()
    // The directory is removed by work that runs off the main actor, so a few yields are not
    // enough on a slow runner.
    try await waitUntil { !FileManager.default.fileExists(atPath: sessionDir.path) }

    #expect(mediaEngine.cancelAllCount >= 1)
    #expect(!FileManager.default.fileExists(atPath: sessionDir.path))
    #expect(activities.isEmpty)
    #expect(hub.commands.search("Convert").isEmpty)

    // Late completion after stop() must not crash or republish anything.
    mediaEngine.releaseHeldConversion()
    await settle()
    #expect(activities.isEmpty)
    #expect(workspace.currentSessionDirectory == nil)
  }

  @Test func ffmpegPathPreferencePersistsAcrossDisableReenable() async throws {
    let root = try makeTempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = makeWorkspace(in: root)
    defer { workspace.cleanup() }

    try register(workspace: workspace)
    await settle()
    let m = try model()
    m.preferences.ffmpegPath = "/opt/homebrew/bin/ffmpeg"

    hub.plugins.setEnabled(false, for: id)
    hub.plugins.setEnabled(true, for: id)
    await settle()

    #expect(try model().preferences.ffmpegPath == "/opt/homebrew/bin/ffmpeg")
  }

  @Test func clearRemovesTempOutputsAndEndsActivities() async throws {
    let root = try makeTempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = makeWorkspace(in: root)
    defer { workspace.cleanup() }
    let input = try makeFile(named: "img.png", in: root)

    try register(workspace: workspace)
    await settle()
    let m = try model()

    m.receiveDroppedFiles([input])
    m.convert()
    await settle()
    let outURL = try #require(m.outputs.first?.url)
    #expect(FileManager.default.fileExists(atPath: outURL.path))

    m.clear()
    #expect(m.stagedInputs.isEmpty)
    #expect(m.outputs.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: outURL.path))
    #expect(activities.isEmpty)
  }

  @Test func capabilitiesAndFFmpegStatusAreCachedNotRecomputedOnEveryRead() async throws {
    let root = try makeTempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = makeWorkspace(in: root)
    defer { workspace.cleanup() }

    try register(workspace: workspace)
    await settle()
    let m = try model()

    let afterStart = mediaEngine.validateCallCount
    for _ in 0..<50 {
      _ = m.capabilities
      _ = m.ffmpegStatusDescription
    }
    #expect(mediaEngine.validateCallCount == afterStart)
    #expect(!m.capabilities.isFFmpegAvailable)
    #expect(m.ffmpegStatusDescription.contains("Not configured"))

    // A path change validates once and the new answer is what the views read.
    let fakeFFmpeg = "/opt/homebrew/bin/ffmpeg"
    mediaEngine.addValidFFmpegPath(fakeFFmpeg)
    m.preferences.ffmpegPath = fakeFFmpeg
    #expect(mediaEngine.validateCallCount == afterStart + 1)
    for _ in 0..<50 {
      _ = m.capabilities
      _ = m.ffmpegStatusDescription
    }
    #expect(mediaEngine.validateCallCount == afterStart + 1)
    #expect(m.capabilities.isFFmpegAvailable)
    #expect(m.ffmpegStatusDescription == "Ready (\(fakeFFmpeg))")

    // An explicit refresh (settings view appeared) picks up a binary that disappeared.
    mediaEngine.removeValidFFmpegPath(fakeFFmpeg)
    m.refreshHostChecks()
    #expect(!m.capabilities.isFFmpegAvailable)
    #expect(m.ffmpegStatusDescription.contains("does not exist"))
  }

  @Test func cancelAfterStopDoesNothing() async throws {
    let root = try makeTempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = makeWorkspace(in: root)
    defer { workspace.cleanup() }

    try register(workspace: workspace)
    await settle()
    let m = try model()

    hub.plugins.setEnabled(false, for: id)
    await settle()
    let cancelsAfterStop = mediaEngine.cancelAllCount

    // A late Cancel (a stale activity action or palette command) must not touch a dead plugin.
    m.cancel()
    #expect(mediaEngine.cancelAllCount == cancelsAfterStop)
    #expect(activities.isEmpty)
    #expect(hub.commands.search("Convert").isEmpty)
  }

  @Test func retryAfterPartialFailureDoesNotDuplicateSucceededInputs() async throws {
    let root = try makeTempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = makeWorkspace(in: root)
    defer { workspace.cleanup() }
    let first = try makeFile(named: "first.png", in: root)
    let second = try makeFile(named: "second.png", in: root)
    imageEngine.setError(ConversionError.conversionFailed("boom"), forFileName: "second.png")

    try register(workspace: workspace)
    await settle()
    let m = try model()

    m.receiveDroppedFiles([first, second])
    m.convert()
    await settle()

    #expect(m.outputs.map(\.name) == ["first.jpg"])
    // The input that already produced a result is gone; only the failed one is left to retry.
    #expect(m.stagedInputs.map(\.name) == ["second.png"])
    #expect(m.notice?.contains("second.png") == true)

    imageEngine.clearErrors()
    m.convert()
    await settle()

    #expect(m.outputs.map(\.sourceName) == ["first.png", "second.png"])
    #expect(m.stagedInputs.isEmpty)
    #expect(
      imageEngine.calls.map(\.input.lastPathComponent) == ["first.png", "second.png", "second.png"])
  }

  @Test func capabilitiesPickUpAnFFmpegThatAppearsAfterTheConfiguredPathWasInvalid() async throws {
    let root = try makeTempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = makeWorkspace(in: root)
    defer { workspace.cleanup() }
    let audio = try makeFile(named: "voice.m4a", in: root)

    try register(workspace: workspace)
    await settle()
    let m = try model()

    // The configured binary is missing at first (for example a Homebrew upgrade in progress).
    let path = "/opt/homebrew/bin/ffmpeg"
    m.preferences.ffmpegPath = path
    #expect(!m.capabilities.isFFmpegAvailable)

    // It is installed while the app runs; the next drop (or opening the view) sees it, so the
    // Convert button does not stay disabled until the user finds some other refresh.
    mediaEngine.addValidFFmpegPath(path)
    m.receiveDroppedFiles([audio])
    #expect(m.capabilities.isFFmpegAvailable)
    #expect(m.selectedTarget == .mp3)

    mediaEngine.removeValidFFmpegPath(path)
    m.refreshHostChecks()
    #expect(!m.capabilities.isFFmpegAvailable)
  }
}
