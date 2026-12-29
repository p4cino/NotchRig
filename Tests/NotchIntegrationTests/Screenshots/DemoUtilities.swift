#if os(macOS)
  import Foundation
  import NotchCore
  import NotchPluginSDK
  import NotchTestSupport
  import PluginKeychain
  import SwiftUI
  import Testing

  @testable import PluginCleaningLock
  @testable import PluginCloudUpload
  @testable import PluginColorPickerQR
  @testable import PluginEqualizer
  @testable import PluginEyeBreak
  @testable import PluginFileConverter
  @testable import PluginLANShare
  @testable import PluginMediaCore
  @testable import PluginNotchTerminal
  @testable import PluginNotifications
  @testable import PluginPerAppAudio
  @testable import PluginQuickCalc
  @testable import PluginShortcuts
  @testable import PluginTeleprompter
  @testable import PluginTranslate
  @testable import PluginVoiceCapture
  @testable import PluginWindowSnapping

  /// The plugins of Waves 4 and 5, with invented data. The plugins are the real ones; every
  /// microphone, network, audio device, window manager, keyboard tap, Keychain and file behind
  /// them is a fake from the plugins' own tests, so nothing here touches the machine it runs on.
  @MainActor
  final class DemoUtilities {
    private let hub: NotchHub
    private let files = DemoUtilitiesFiles()

    // Converter
    private let converterImages = FileConverterFakeImageEngine()
    private let converterMedia = FileConverterFakeMediaEngine()
    private let converterDocuments = FileConverterFakeDocumentEngine()
    private let converterWorkspace = LocalOutputWorkspace(sessionPrefix: "notchhub-demo-")

    // Calculator and terminal
    private let calcHTTP = QuickCalcFakeHTTPClient()
    private let terminalRunner = NotchTerminalFakeProcessRunner()
    private let terminalHistory = NotchTerminalMemoryHistoryStore()

    // Voice
    private let voiceTranscriber = VoiceCaptureFakeTranscriber()
    private let voiceDispatch = VoiceCaptureDispatchRecorder()
    /// The app that dictation inserts into, and everything that insertion would touch.
    private let voiceInsert = VoiceInsertFakePlatform()

    // Cloud upload
    private let uploadKeychain = CloudUploadFakeKeychain()
    private let uploadHTTP = CloudUploadStubHTTPClient(answers: [
      .init(
        status: 200,
        body: Data(
          #"{"id":"1Demo","webViewLink":"https://drive.google.com/file/d/1Demo/view"}"#.utf8))
    ])

    // Color, translation, shortcuts
    private let colorSampler = ColorPickerQRFakeSampler()
    private let colorScanner = ColorPickerQRFakeScannerState()
    private let translateEngine = TranslateFakeEngineState()
    private let shortcutsRunner = ShortcutsFakeRunnerState()

    // LAN share
    private let lanServer = LANShareFakeServer()

    // Notifications
    private let notificationsIngestor = NotificationsFakeIngestor()
    private let notificationsClock = NotificationsManualClock()

    // Audio
    private let mixerRecorder = PerAppAudioTapRecorder()
    private let mixerAccess = PerAppAudioFakeAccess()
    private let mixerProcesses: PerAppAudioFakeProcessObserver
    private let mixerRoutes: PerAppAudioFakeRouteObserver
    private let equalizerRecorder = EqualizerTapRecorder()
    private let equalizerAccess = EqualizerFakeAccess()
    private let equalizerCalls: EqualizerFakeCallDetector
    private let equalizerRoutes: EqualizerFakeRouteObserver
    private let equalizerExclusions: EqualizerFakeExcludedProcessObserver
    private let equalizerOutputActivity: EqualizerFakeOutputActivityObserver

    // System
    private let cleaningGuard = CleaningLockFakeGuard()
    private let eyeObserver = EyeBreakFakeObserver()
    private let eyeClock: EyeBreakFakeClock
    private let snapper = WindowSnappingFakeSnapper(
      displays: [
        SnapDisplay(
          id: "demo", frame: SnapRect(x: 0, y: 0, width: 1512, height: 982),
          visibleFrame: SnapRect(x: 0, y: 50, width: 1512, height: 908), isPrimary: true)
      ],
      currentFrame: .success(SnapRect(x: 220, y: 180, width: 700, height: 460)))

    init(hub: NotchHub) {
      self.hub = hub
      mixerProcesses = PerAppAudioFakeProcessObserver(recorder: mixerRecorder)
      mixerRoutes = PerAppAudioFakeRouteObserver(recorder: mixerRecorder)
      equalizerCalls = EqualizerFakeCallDetector(recorder: equalizerRecorder)
      equalizerRoutes = EqualizerFakeRouteObserver(recorder: equalizerRecorder)
      equalizerExclusions = EqualizerFakeExcludedProcessObserver(recorder: equalizerRecorder)
      equalizerOutputActivity = EqualizerFakeOutputActivityObserver(recorder: equalizerRecorder)
      // The break timer is anchored so that its clock reads the real time once the demo has
      // advanced it by 11 minutes.
      eyeClock = EyeBreakFakeClock(now: Date().addingTimeInterval(-11 * 60))
    }

    // MARK: Registration, in the order of the app

    func registerEveryday() throws {
      let first = hub.plugins.entries.count
      let images = converterImages
      let media = converterMedia
      let documents = converterDocuments
      let workspace = converterWorkspace
      try hub.plugins.register(FileConverterPlugin.self) {
        FileConverterPlugin(
          services: FileConverterServices(
            image: images, media: media, document: documents, workspace: workspace,
            clock: .system, reveal: { _ in }))
      }

      let calcHTTP = calcHTTP
      try hub.plugins.register(QuickCalcPlugin.self) {
        QuickCalcPlugin(services: {
          QuickCalcServices(
            httpClient: calcHTTP, pasteboard: QuickCalcFakePasteboard(),
            presenter: QuickCalcFakePresenter(), now: { Date() })
        })
      }

      let transcriber = voiceTranscriber
      let dispatch = voiceDispatch
      let insert = voiceInsert.services
      try hub.plugins.register(VoiceCapturePlugin.self) {
        VoiceCapturePlugin(makeServices: {
          VoiceCapturePlugin.Services(
            transcriber: transcriber, intentParser: VoiceCaptureFakeParser(),
            permissions: VoiceCaptureFakePermissions(), eventKit: VoiceCaptureFakeEventKit(),
            dispatcher: dispatch.dispatcher, hotkey: VoiceCaptureFakeHotkey(), time: .system,
            insert: insert)
        })
      }

      let keychain = uploadKeychain
      let http = uploadHTTP
      let reader = CloudUploadFakeFileReader(
        result: .success(
          CloudUploadFilePayload(
            fileName: "Quarterly-Report.pdf", fileExtension: "pdf",
            mimeType: "application/pdf", data: Data("demo".utf8))))
      try hub.plugins.register(CloudUploadPlugin.self) {
        CloudUploadPlugin(
          keychain: keychain, httpClient: http, fileReader: reader, now: { Date() })
      }

      let sampler = colorSampler
      let scannerState = colorScanner
      try hub.plugins.register(ColorPickerQRPlugin.self) {
        ColorPickerQRPlugin(services: {
          ColorPickerQRServices(
            pasteboard: ColorPickerQRFakePasteboard(), sampler: sampler,
            permissionPrompt: ColorPickerQRFakePermissionPrompt(),
            scanner: ColorPickerQRFakeScanner(state: scannerState),
            urlOpener: ColorPickerQRFakeURLOpener())
        })
      }

      let engine = TranslateFakeEngine(state: translateEngine)
      try hub.plugins.register(TranslatePlugin.self) {
        TranslatePlugin(services: {
          TranslateServices(
            engine: engine, dictionary: TranslateFakeDictionary(definition: nil),
            clipboard: TranslateFakeClipboard(), pasteboard: TranslateFakePasteboard(),
            inputPanel: TranslateFakeInputPanel())
        })
      }

      let shortcuts = ShortcutsFakeRunner(state: shortcutsRunner)
      try hub.plugins.register(ShortcutsPlugin.self) { ShortcutsPlugin(runner: { shortcuts }) }

      let server = lanServer
      try hub.plugins.register(LANSharePlugin.self) {
        LANSharePlugin(
          services: LANShareServices(
            serverFactory: { server },
            addressProvider: LANShareFakeAddressProvider([
              LANShareAddress(interfaceName: "en0", ipAddress: "192.168.1.24")
            ]),
            qrRenderer: SystemLANShareQRRenderer(), fileOpener: SystemLANShareFileOpener(),
            tokenGenerator: { "Zm9vYmFyYmF6cXV4ZGVtb3Rva2VuMDEyMzQ1Njc" }, clock: .system,
            copyToClipboard: { _ in }))
      }
      let script = TeleprompterMemoryStore(text: Self.teleprompterScript)
      try hub.plugins.register(TeleprompterPlugin.self) {
        TeleprompterPlugin(clock: .system, store: { script }, panel: { TeleprompterFakePanel() })
      }

      let notificationsIngestor = notificationsIngestor
      let notificationsClock = notificationsClock.notificationClock
      try hub.plugins.register(NotificationsPlugin.self) {
        NotificationsPlugin(
          ingestorFactory: { notificationsIngestor }, clock: notificationsClock)
      }

      // Enable all demoed plugins registered in this group (most are off by default).
      for entry in hub.plugins.entries[first...] where !hub.plugins.isEnabled(entry.id) {
        hub.plugins.setEnabled(true, for: entry.id)
      }
    }

    func registerMedia(media: MediaCoordinator) throws {
      let first = hub.plugins.entries.count
      let recorder = mixerRecorder
      let access = mixerAccess
      let processes = mixerProcesses
      let routes = mixerRoutes
      try hub.plugins.register(PerAppAudioPlugin.self) {
        PerAppAudioPlugin(
          services: PerAppAudioServices(
            makeBackend: { recorder.makeBackend() }, access: access, processes: processes,
            routes: routes, exclusions: PerAppAudioFakeExclusionPublisher(), open: { _ in },
            buildIdentity: "demo"))
      }

      let equalizerRecorder = equalizerRecorder
      let equalizerAccess = equalizerAccess
      let calls = equalizerCalls
      let equalizerRoutes = equalizerRoutes
      let exclusions = equalizerExclusions
      let outputActivity = equalizerOutputActivity
      try hub.plugins.register(EqualizerPlugin.self) {
        EqualizerPlugin(
          media: media,
          services: EqualizerServices(
            makeBackend: { equalizerRecorder.makeBackend() }, access: equalizerAccess,
            calls: calls, routes: equalizerRoutes, excludedProcesses: exclusions,
            outputActivity: outputActivity, open: { _ in },
            buildIdentity: "demo"))
      }
      for entry in hub.plugins.entries[first...] where !hub.plugins.isEnabled(entry.id) {
        hub.plugins.setEnabled(true, for: entry.id)
      }
    }

    func registerDeveloper() throws {
      let first = hub.plugins.entries.count
      let runner = terminalRunner
      let history = terminalHistory
      try hub.plugins.register(NotchTerminalPlugin.self) {
        NotchTerminalPlugin(services: {
          TerminalServices(
            runner: runner, historyStore: history, pasteboard: NotchTerminalFakePasteboard(),
            presenter: NotchTerminalFakePresenter(),
            directoryValidator: NotchTerminalFakeDirectoryValidator(
              directories: ["/Users/demo/notch-hub"], executables: ["/usr/bin/git"]),
            hostEnvironment: {
              ["HOME": "/Users/demo/notch-hub", "USER": "demo", "PATH": "/usr/bin"]
            },
            now: { Date() }, makeID: { UUID() },
            sleep: { try await Task.sleep(for: .seconds($0)) })
        })
      }
      for entry in hub.plugins.entries[first...] where !hub.plugins.isEnabled(entry.id) {
        hub.plugins.setEnabled(true, for: entry.id)
      }
    }

    func registerSystem() throws {
      let first = hub.plugins.entries.count
      let inputGuard = cleaningGuard
      try hub.plugins.register(CleaningLockPlugin.self) {
        CleaningLockPlugin(
          inputGuard: inputGuard, permissions: CleaningLockFakePermissions(), clock: .system)
      }
      let observer = eyeObserver
      let eyeClock = eyeClock.clock
      try hub.plugins.register(EyeBreakPlugin.self) {
        EyeBreakPlugin(observer: observer, clock: eyeClock)
      }
      let snapper = snapper
      try hub.plugins.register(WindowSnappingPlugin.self) {
        WindowSnappingPlugin(
          snapper: snapper, permissions: WindowSnappingFakePermissions(),
          dragWatcher: WindowSnappingFakeWatcher())
      }
      for entry in hub.plugins.entries[first...] where !hub.plugins.isEnabled(entry.id) {
        hub.plugins.setEnabled(true, for: entry.id)
      }
    }

    // MARK: State

    /// Three photos dropped on the notch, with JPEG chosen as the target.
    func stagePhotos() throws {
      let model = try #require(try plugin(FileConverterPlugin.self).model)
      model.receiveDroppedFiles(
        try files.make([
          ("Berlin-Skyline.heic", 3_100_000), ("Team-Offsite.heic", 2_800_000),
          ("Menu-Draft.png", 640_000),
        ]))
      model.selectTarget(.jpg)
    }

    func clearConverter() throws {
      try #require(try plugin(FileConverterPlugin.self).model).clear()
    }

    /// A command that has just finished.
    func runTerminalCommand() async throws {
      let model = try #require(try plugin(NotchTerminalPlugin.self).model)
      let output =
        "fb2a90e Merge pull request #86 from p4cino/t3/wave5-lan-share-40\n"
        + "5cc9233 Merge pull request #81 from p4cino/t3/wave4-utils-trio-35\n"
        + "2a7b872 Merge pull request #85 from p4cino/t3/wave5-wellbeing-cloud-45"
      _ = model.runCommand("git log --oneline -3")
      await settle()
      let handle = try #require(terminalRunner.lastHandle)
      handle.emitSnapshot(output)
      try await waitUntil { model.outputText == output }
      handle.finish(
        TerminalProcessResult(
          exitCode: 0, output: output, wasTruncated: false, wasCancelled: false, timedOut: false))
      try await waitUntil { !model.isRunning }
    }

    func clearTerminal() throws {
      try #require(try plugin(NotchTerminalPlugin.self).model).clearHistory()
    }

    /// A sentence that creates a calendar event, which always waits for a confirmation.
    func hearVoiceCommand() async throws {
      voiceTranscriber.state.withLock {
        $0.result = .success("schedule design review tomorrow at 2 pm")
      }
      let model = try #require(try plugin(VoiceCapturePlugin.self).model)
      model.beginCapture()
      try await waitUntil {
        if case .awaitingConfirmation = model.phase { return true }
        return false
      }
    }

    func dismissVoiceCommand() throws {
      try #require(try plugin(VoiceCapturePlugin.self).model).cancel()
    }

    /// A sentence dictated while Notes is in front, waiting for Insert.
    func hearDictation() async throws {
      voiceTranscriber.state.withLock {
        $0.result = .success("Let's move the design review to Thursday and invite the whole team.")
      }
      let model = try #require(try plugin(VoiceCapturePlugin.self).model)
      model.beginDictation()
      try await waitUntil { model.insertion.hasPending }
    }

    func dismissDictation() throws {
      try #require(try plugin(VoiceCapturePlugin.self).model).cancel()
    }

    /// Four colors picked in a row.
    func pickColors() async throws {
      let model = try #require(try plugin(ColorPickerQRPlugin.self).model)
      let colors = [
        ColorValue(red: 0.04, green: 0.52, blue: 1.0, alpha: 1),
        ColorValue(red: 0.20, green: 0.78, blue: 0.35, alpha: 1),
        ColorValue(red: 1.0, green: 0.62, blue: 0.04, alpha: 1),
        ColorValue(red: 0.69, green: 0.32, blue: 0.87, alpha: 1),
      ]
      for color in colors {
        colorSampler.nextColor = color
        model.pickColor()
        await settle()
      }
    }

    func translate() async throws {
      await translateEngine.setTranslatedText(
        "Dzień dobry, czy możemy przełożyć spotkanie na jutro?")
      let model = try #require(try plugin(TranslatePlugin.self).model)
      model.translate("Good morning, can we move the meeting to tomorrow?")
      try await waitUntil { model.lastResult != nil }
    }

    func showShortcuts() async throws {
      await shortcutsRunner.setListResult(
        .success([
          "Resize Image", "Start Focus Session", "Log Water", "Morning Routine", "Send Standup",
          "Toggle Dark Mode", "Park Car",
        ]))
      let model = try #require(try plugin(ShortcutsPlugin.self).model)
      model.refreshShortcuts()
      try await waitUntil { model.hasLoadedOnce }
      for name in ["Start Focus Session", "Morning Routine", "Toggle Dark Mode"] {
        model.togglePin(name)
      }
    }

    /// Nothing is connected: the tab asks for Google Drive to be connected in Settings. The only
    /// button that connects an account is there, so this is how far the tab itself goes.
    func showCloudUploadConnect() async throws {
      let model = try #require(try plugin(CloudUploadPlugin.self).model)
      await model.removeToken(for: .googleDrive)
      model.selectProvider(.googleDrive)
    }

    /// A Google Drive token is saved and a PDF is dropped on the notch.
    func uploadReport() async throws {
      let model = try #require(try plugin(CloudUploadPlugin.self).model)
      _ = await model.saveToken("ya29.demo-access-token", for: .googleDrive)
      model.handleDroppedFiles([try files.make([("Quarterly-Report.pdf", 1_800_000)])[0]])
      try await waitUntil { model.lastResult != nil }
    }

    /// A file is shared on the local network and nobody has downloaded it yet.
    func shareOnLAN() async throws {
      let model = try #require(try plugin(LANSharePlugin.self).model)
      model.receiveDroppedFiles([try files.make([("Conference-Slides.pdf", 5_400_000)])[0]])
      let session = try #require(lanServer.startCalls.last)
      lanServer.emit(.ready(sessionID: session.sessionID, port: 52_817))
      try await waitUntil {
        if case .sharing = model.state { return true }
        return false
      }
    }

    func stopLANShare() throws {
      try #require(try plugin(LANSharePlugin.self).model).stopSharing()
    }

    func connectMixer() async throws {
      mixerProcesses.processes = [
        AudioProcessInfo(
          bundleID: "com.spotify.client", displayName: "Spotify", objectIDs: [101, 102],
          isRunningOutput: true),
        AudioProcessInfo(
          bundleID: "com.apple.Safari", displayName: "Safari", objectIDs: [201],
          isRunningOutput: true),
        AudioProcessInfo(
          bundleID: "com.tinyspeck.slackmacgap", displayName: "Slack", objectIDs: [301],
          isRunningOutput: true),
        AudioProcessInfo(
          bundleID: "com.apple.Music", displayName: "Music", objectIDs: [401],
          isRunningOutput: false),
      ]
      mixerAccess.immediateAnswer = true
      let model = try #require(try plugin(PerAppAudioPlugin.self).model)
      model.connect()
      try await waitUntil { model.isConnected }
      model.setVolume(0.45, for: "com.spotify.client")
      model.setMuted(true, for: "com.tinyspeck.slackmacgap")
      await settle()
    }

    func connectEqualizer() async throws {
      let model = try #require(try plugin(EqualizerPlugin.self).model)
      model.connect()
      await settle()
      equalizerAccess.resolve(true)
      try await waitUntil { model.isConnected }
      model.selectPreset(.bassBoost)
      await settle()
    }

    /// The lock is on, with the fake keyboard guard that blocks nothing.
    func lockForCleaning() async throws {
      let model = try #require(try plugin(CleaningLockPlugin.self).model)
      await model.startLock()
      try #require(model.isLocked)
    }

    func unlockCleaning() async throws {
      let model = try #require(try plugin(CleaningLockPlugin.self).model)
      model.unlock()
      await settle()
    }

    /// Eleven minutes into a 20 minute work interval.
    func startEyeBreakCycle() async throws {
      let model = try #require(try plugin(EyeBreakPlugin.self).model)
      model.startTimer()
      await settle()
      await eyeClock.advance(by: 11 * 60)
    }

    func stopEyeBreak() throws {
      try #require(try plugin(EyeBreakPlugin.self).model).resetTimer()
    }

    /// The Movement section with a reminder on screen. The tab opens on it for as long as one is
    /// due.
    func showMovementReminder() throws {
      let movement = try #require(try plugin(EyeBreakPlugin.self).movementModel)
      movement.startReminders()
      movement.remindNow()
      try #require(movement.state.isDue)
    }

    func stopMovementReminders() throws {
      try #require(try plugin(EyeBreakPlugin.self).movementModel).stopReminders()
    }

    func snapWindow() async throws {
      let model = try #require(try plugin(WindowSnappingPlugin.self).model)
      _ = await model.snap(.leftHalf)
    }

    func showNotifications() async throws {
      let model = try #require(try plugin(NotificationsPlugin.self).model)
      model.settings.liveActivityEnabled = false
      let now = notificationsClock.now
      notificationsIngestor.emit(
        NotificationItem(
          id: "demo-notif-1", bundleID: "com.apple.mail", appName: "Mail",
          title: "Design review moved to 15:00",
          body: "Updated the agenda and attached the latest Figma notes.",
          receivedAt: now.addingTimeInterval(-120)))
      notificationsIngestor.emit(
        NotificationItem(
          id: "demo-notif-2", bundleID: "com.github.GitHub", appName: "GitHub",
          title: "PR #94 approved",
          body: "External plugin isolation and trust dialog passed review.",
          receivedAt: now.addingTimeInterval(-360)))
      notificationsIngestor.emit(
        NotificationItem(
          id: "demo-notif-3", bundleID: "com.apple.iCal", appName: "Calendar",
          title: "Sprint retrospective tomorrow",
          body: "10:00 AM in Studio Room B.",
          receivedAt: now.addingTimeInterval(-900), isRead: true))
      await settle()
    }

    func clearNotifications() throws {
      try #require(try plugin(NotificationsPlugin.self).model).dismissAll()
    }

    private static let teleprompterScript = """
      Good morning, everyone, and thank you for joining.

      Today I will show you how the notch becomes a quiet \
      control center for your Mac.

      First, the basics: one hover opens it, one swipe changes the tool.

      Then the part I like best. Everything stays on this Mac. \
      No account, no tracking, no surprises.
      """

    private func plugin<Plugin: NotchPlugin>(_ type: Plugin.Type) throws -> Plugin {
      try #require(hub.plugins.activePlugin(type.manifest.id) as? Plugin)
    }
  }

  /// Small sparse files in a temporary folder, for the plugins that take dropped files.
  @MainActor
  private final class DemoUtilitiesFiles {
    private let folder = FileManager.default.temporaryDirectory
      .appending(path: "NotchHubDemoWaves-\(UUID().uuidString)", directoryHint: .isDirectory)

    func make(_ specs: [(name: String, bytes: UInt64)]) throws -> [URL] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      return try specs.map { name, bytes in
        let file = folder.appending(path: name)
        try Data(name.utf8).write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.truncate(atOffset: bytes)
        return file
      }
    }

    deinit {
      try? FileManager.default.removeItem(at: folder)
    }
  }
#endif
