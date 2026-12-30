import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginCameraMirror

@MainActor
struct PluginCameraMirrorTests {
  @MainActor
  final class OpenedURLs {
    var urls: [URL] = []
  }

  private static let privacySettings =
    "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"

  private let store = InMemoryStore()
  private let hub: NotchRig
  private let opened = OpenedURLs()
  private let id = CameraMirrorPlugin.manifest.id

  init() {
    hub = NotchRig(store: store)
  }

  @discardableResult
  private func start(access: CameraAccess = .granted) throws -> MockCameraSource {
    let source = MockCameraSource(access: access)
    try register(source)
    return source
  }

  private func register(_ source: MockCameraSource) throws {
    let opened = opened
    try hub.plugins.register(CameraMirrorPlugin.self) {
      CameraMirrorPlugin(source: source, open: { opened.urls.append($0) })
    }
    hub.plugins.setEnabled(true, for: CameraMirrorPlugin.manifest.id)
  }

  private func activeModel() throws -> CameraMirrorModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? CameraMirrorPlugin)
    return try #require(plugin.model)
  }

  private var commandKeys: Set<String> { Set(hub.commands.search("").map(\.id.key)) }

  private func performCommand(_ key: String) throws {
    let command = try #require(hub.commands.search("").first { $0.id.key == key })
    #expect(hub.commands.perform(command.id))
  }

  // MARK: Manifest

  @Test func manifestIsEnabledByDefaultAndDeclaresOnlyCamera() {
    let manifest = CameraMirrorPlugin.manifest
    #expect(manifest.id == PluginID("dev.notchrig.camera-mirror"))
    #expect(manifest.shortName == "Mirror")
    #expect(manifest.category == .communication)
    #expect(!manifest.isEnabledByDefault)
    #expect(manifest.tabGroup == .calls)
    #expect(manifest.permissions == [.camera])
  }

  // MARK: Start never touches the camera

  @Test func startingTouchesNothing() async throws {
    let source = try start(access: .undetermined)
    await settle()

    #expect(source.accessReads == 0)
    #expect(source.prompts == 0)
    #expect(source.sessions.isEmpty)
    #expect(try activeModel().phase == .idle)
    #expect(commandKeys.isEmpty)
  }

  // MARK: Granted access

  @Test func grantedAccessRunsOneSession() async throws {
    let source = try start(access: .granted)
    try activeModel().showPreview()
    await settle()

    #expect(source.sessions.count == 1)
    let session = try #require(source.sessions.first)
    #expect(session.startCount == 1)
    #expect(session.isCameraOn)
    #expect(try activeModel().phase == .running)
    #expect(commandKeys == ["stop"])
    #expect(source.prompts == 0)
  }

  @Test func showingPreviewTwiceNeverStartsSecondSession() async throws {
    let source = try start(access: .granted)
    let model = try activeModel()
    model.showPreview()
    model.showPreview()
    await settle()
    model.showPreview()
    await settle()

    #expect(source.sessions.count == 1)
    #expect(source.sessions.first?.startCount == 1)
    #expect(model.phase == .running)
  }

  @Test func stoppingTurnsCameraOffExactlyOnceAndIsIdempotent() async throws {
    let source = try start(access: .granted)
    let model = try activeModel()
    model.showPreview()
    await settle()

    model.stopPreview()
    model.stopPreview()
    await settle()

    let session = try #require(source.sessions.first)
    #expect(session.stopCount == 1)
    #expect(!session.isCameraOn)
    #expect(model.phase == .idle)
    #expect(model.session == nil)
    #expect(commandKeys.isEmpty)
  }

  @Test func stopCommandStopsThePreview() async throws {
    let source = try start(access: .granted)
    try activeModel().showPreview()
    await settle()

    try performCommand("stop")
    await settle()

    #expect(source.sessions.first?.isCameraOn == false)
    #expect(try activeModel().phase == .idle)
  }

  @Test func leavingTheViewTurnsCameraOff() async throws {
    let source = try start(access: .granted)
    let model = try activeModel()
    model.showPreview()
    await settle()

    model.viewDidDisappear()
    await settle()

    #expect(source.sessions.first?.isCameraOn == false)
    #expect(model.phase == .idle)
  }

  // MARK: Permission

  @Test func undeterminedAccessPromptsOnceThroughContextThenRuns() async throws {
    let source = try start(access: .undetermined)
    try activeModel().showPreview()
    await settle()

    #expect(source.prompts == 1)
    #expect(source.sessions.count == 1)
    #expect(try activeModel().phase == .running)
    #expect(try activeModel().access == .granted)
  }

  @Test func refusedPromptLeavesIdleWithDeniedAccessAndNoSession() async throws {
    let source = try start(access: .undetermined)
    source.answersPrompt = { false }
    let model = try activeModel()
    model.showPreview()
    await settle()

    #expect(model.phase == .idle)
    #expect(model.access == .denied)
    #expect(source.sessions.isEmpty)
    #expect(opened.urls.isEmpty)
  }

  @Test func refusalIsNotPromptedAgainAndOpensSettings() async throws {
    let source = try start(access: .undetermined)
    source.answersPrompt = { false }
    let model = try activeModel()
    model.showPreview()
    await settle()

    model.showPreview()
    await settle()

    #expect(source.prompts == 1)
    #expect(source.sessions.isEmpty)
    #expect(opened.urls.map(\.absoluteString) == [Self.privacySettings])
  }

  @Test func deniedAccessOpensSettingsWithoutPrompting() async throws {
    let source = try start(access: .denied)
    let model = try activeModel()
    model.showPreview()
    await settle()

    #expect(source.prompts == 0)
    #expect(source.sessions.isEmpty)
    #expect(model.phase == .idle)
    #expect(opened.urls.map(\.absoluteString) == [Self.privacySettings])
  }

  @Test func checkAccessPicksUpChangeMadeInSettings() throws {
    let source = try start(access: .denied)
    let model = try activeModel()
    model.checkAccess()
    #expect(model.access == .denied)

    source.storedAccess = .granted
    model.checkAccess()
    #expect(model.access == .granted)
    #expect(source.prompts == 0)
  }

  // MARK: Disabling and interruption

  @Test func disablingWhileRunningStopsCameraAndRemovesCommands() async throws {
    let source = try start(access: .granted)
    try activeModel().showPreview()
    await settle()

    hub.plugins.setEnabled(false, for: id)
    await settle()

    #expect(source.sessions.first?.isCameraOn == false)
    #expect(hub.plugins.activePlugin(id) == nil)
    #expect(commandKeys.isEmpty)
  }

  @Test func disablingDuringPromptThenAcceptingCreatesNoSession() async throws {
    let source = try start(access: .undetermined)
    source.answersPrompt = { [hub, id] in
      hub.plugins.setEnabled(false, for: id)
      return true
    }
    try activeModel().showPreview()
    await settle()

    #expect(source.prompts == 1)
    #expect(source.sessions.isEmpty)
    #expect(hub.plugins.activePlugin(id) == nil)
  }

  @Test func disablingWhileStartIsSuspendedStopsSessionWhenReleased() async throws {
    let source = try start(access: .granted)
    source.holdsStart = true
    let model = try activeModel()
    model.showPreview()
    await settle()

    hub.plugins.setEnabled(false, for: id)
    await settle()
    let session = try #require(source.sessions.first)
    session.releaseStart()
    await settle()

    #expect(session.stopCount >= 1)
    #expect(!session.isCameraOn)
    #expect(model.phase != .running)
    #expect(model.phase == .idle)
  }

  @Test func stoppingWhileStartIsInFlightLeavesNoRunningSession() async throws {
    let source = try start(access: .granted)
    source.holdsStart = true
    let model = try activeModel()
    model.showPreview()
    await settle()

    model.stopPreview()
    let session = try #require(source.sessions.first)
    session.releaseStart()
    await settle()

    #expect(!session.isCameraOn)
    #expect(model.phase == .idle)
    #expect(model.session == nil)
  }

  @Test(arguments: [CameraFailure.noCamera, .cannotStart])
  func failedStartReportsFailureStopsSessionAndCanRetry(failure: CameraFailure) async throws {
    let source = try start(access: .granted)
    source.startFailure = failure
    let model = try activeModel()
    model.showPreview()
    await settle()

    #expect(model.phase == .failed(failure))
    let failed = try #require(source.sessions.first)
    #expect(!failed.isCameraOn)
    #expect(failed.stopCount >= 1)

    source.startFailure = nil
    model.showPreview()
    await settle()

    #expect(source.sessions.count == 2)
    #expect(source.sessions.last?.isCameraOn == true)
    #expect(model.phase == .running)
  }

  @Test func interruptionWhileRunningStopsCameraAndFails() async throws {
    let source = try start(access: .granted)
    let model = try activeModel()
    model.showPreview()
    await settle()
    let session = try #require(source.sessions.first)

    session.fireFailure(.interrupted)
    await settle()

    #expect(!session.isCameraOn)
    #expect(model.phase == .failed(.interrupted))
    #expect(model.session == nil)
    #expect(commandKeys.isEmpty)
  }

  @Test func callbackAfterStopIsIgnored() async throws {
    let source = try start(access: .granted)
    let model = try activeModel()
    model.showPreview()
    await settle()
    let session = try #require(source.sessions.first)
    model.stopPreview()

    session.fireFailure(.interrupted)
    await settle()

    #expect(session.failuresAfterStop == 1)
    #expect(model.phase == .idle)
  }

  @Test func leavingTheViewWhileThePromptIsOpenKeepsTheCameraOffAfterGrant() async throws {
    let source = try start(access: .undetermined)
    var answer: CheckedContinuation<Bool, Never>?
    source.answersPrompt = {
      await withCheckedContinuation { answer = $0 }
    }
    let model = try activeModel()
    model.showPreview()
    await settle()
    #expect(model.phase == .requestingAccess)

    model.viewDidDisappear()
    answer?.resume(returning: true)
    await settle()

    #expect(source.sessions.isEmpty)
    #expect(model.phase == .idle)
    #expect(commandKeys.isEmpty)
  }

  @Test func leavingTheViewWhileStartingTurnsCameraOffOnceItFinishes() async throws {
    let source = try start(access: .granted)
    source.holdsStart = true
    let model = try activeModel()
    model.showPreview()
    await settle()
    #expect(model.phase == .starting)

    model.viewDidDisappear()
    let session = try #require(source.sessions.first)
    session.releaseStart()
    await settle()

    #expect(!session.isCameraOn)
    #expect(model.phase == .idle)
    #expect(model.session == nil)
  }

  @Test func restartingWhileTheFirstStartIsHeldKeepsOnlyTheNewSessionOn() async throws {
    let source = try start(access: .granted)
    source.holdsStart = true
    let model = try activeModel()
    model.showPreview()
    await settle()
    model.stopPreview()

    source.holdsStart = false
    model.showPreview()
    await settle()
    let (first, second) = try (#require(source.sessions.first), #require(source.sessions.last))
    first.releaseStart()
    await settle()

    #expect(source.sessions.count == 2)
    #expect(!first.isCameraOn)
    #expect(second.isCameraOn)
    #expect(model.phase == .running)
  }

  @Test func interruptionWhileStartingFailsAndLaterFinishLeavesCameraOff() async throws {
    let source = try start(access: .granted)
    source.holdsStart = true
    let model = try activeModel()
    model.showPreview()
    await settle()
    let session = try #require(source.sessions.first)

    session.fireFailure(.interrupted)
    session.releaseStart()
    await settle()

    #expect(!session.isCameraOn)
    #expect(model.phase == .failed(.interrupted))
    #expect(model.session == nil)
  }

  // MARK: Lifecycle

  @Test func shutDownIsIdempotentAndBlocksLaterStarts() async throws {
    let source = try start(access: .granted)
    let model = try activeModel()
    model.showPreview()
    await settle()

    model.shutDown()
    model.shutDown()
    model.showPreview()
    await settle()

    #expect(source.sessions.count == 1)
    #expect(source.sessions.first?.stopCount == 1)
    #expect(model.phase == .idle)
  }

  @Test func reenablingCreatesFreshIdleModel() async throws {
    let source = try start(access: .granted)
    let first = try activeModel()
    first.showPreview()
    await settle()

    hub.plugins.setEnabled(false, for: id)
    hub.plugins.setEnabled(true, for: id)
    await settle()

    let second = try activeModel()
    #expect(second !== first)
    #expect(second.phase == .idle)
    #expect(second.session == nil)
    #expect(source.sessions.count == 1)
    #expect(source.sessions.first?.isCameraOn == false)
  }

  #if os(macOS)
    @Test func expandedViewExistsWhileActive() throws {
      try start(access: .granted)
      let plugin = try #require(hub.plugins.activePlugin(id))
      #expect(plugin.makeExpandedView() != nil)
    }
  #endif
}
