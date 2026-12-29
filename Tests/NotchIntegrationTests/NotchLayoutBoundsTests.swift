#if os(macOS)
  import AppKit
  import Foundation
  import NotchCore
  import NotchPluginSDK
  import NotchTestSupport
  import SwiftUI
  import Testing

  @testable import PluginColorPickerQR
  @testable import PluginFileConverter
  @testable import PluginLANShare
  @testable import PluginNotchTerminal
  @testable import PluginQuickCalc

  @Suite("NotchLayoutBounds")
  @MainActor
  struct NotchLayoutBoundsTests {
    /// Real available content box inside the expanded notch on `Mac17,8`.
    private static let bounds = CGSize(width: 608, height: 192)
    private static let tolerance: CGFloat = 0.5

    @Test func notchTerminalFitsExpandedNotch() async throws {
      let runner = NotchTerminalFakeProcessRunner()
      let history = NotchTerminalMemoryHistoryStore()
      let now = Date(timeIntervalSince1970: 1_700_000_000)
      history.initial = TerminalHistoryLoad(
        entries: (1...4).map { index in
          TerminalHistoryEntry(
            id: UUID(),
            command: "git log --oneline -\(index)",
            workingDirectory: "/Users/tester/notch-hub",
            usedShellMode: false,
            startedAt: now.addingTimeInterval(Double(-index * 60)),
            durationSeconds: 0.12,
            exitCode: 0,
            wasCancelled: false,
            timedOut: false,
            wasTruncated: false,
            outputPreview: "commit-\(index)"
          )
        }
      )

      let hub = NotchHub(store: InMemoryStore())
      try hub.plugins.register(NotchTerminalPlugin.self) {
        NotchTerminalPlugin(services: {
          TerminalServices(
            runner: runner,
            historyStore: history,
            pasteboard: NotchTerminalFakePasteboard(),
            presenter: NotchTerminalFakePresenter(),
            directoryValidator: NotchTerminalFakeDirectoryValidator(
              directories: ["/Users/tester/notch-hub"],
              executables: ["/usr/bin/git"]
            ),
            hostEnvironment: {
              ["HOME": "/Users/tester/notch-hub", "USER": "tester", "PATH": "/usr/bin"]
            },
            now: { now },
            makeID: { UUID() },
            sleep: { try await Task.sleep(for: .seconds($0)) }
          )
        })
      }
      hub.plugins.setEnabled(true, for: NotchTerminalPlugin.manifest.id)

      let plugin = try #require(
        hub.plugins.activePlugin(NotchTerminalPlugin.manifest.id) as? NotchTerminalPlugin)
      let model = try #require(plugin.model)
      model.pinCommand("git status", usedShellMode: false)
      model.pinCommand("git diff --stat", usedShellMode: false)

      let output = (1...8).map { "line \($0): abcdef0123456789 sample command output" }
        .joined(separator: "\n")
      _ = model.runCommand("git log --oneline -8")
      await settle()
      let handle = try #require(runner.lastHandle)
      handle.emitSnapshot(output)
      try await waitUntil { model.outputText == output }
      handle.finish(
        TerminalProcessResult(
          exitCode: 0,
          output: output,
          wasTruncated: false,
          wasCancelled: false,
          timedOut: false
        )
      )
      try await waitUntil { !model.isRunning }

      try #require(model.settings.values.pinnedCommands.count == 2)
      try #require(model.history.count >= 4)

      assertFitsBounds(NotchTerminalView(model: model))
    }

    @Test func quickCalcFitsExpandedNotch() throws {
      let fixture = try QuickCalcFixture()
      let model = try fixture.model()
      for expression in ["15% of 240", "2^16 - 1", "10 km to mi", "50 USD to EUR"] {
        _ = model.submit(expression, copyToPasteboard: false)
      }

      try #require(model.lastResult != nil)
      try #require(model.history.count == 4)

      assertFitsBounds(QuickCalcView(model: model))
    }

    @Test func fileConverterFitsExpandedNotch() async throws {
      let files = LayoutBoundsTempFiles()
      let workspace = LocalOutputWorkspace(sessionPrefix: "notchhub-layout-bounds-")
      defer { workspace.cleanup() }

      let hub = NotchHub(store: InMemoryStore())
      try hub.plugins.register(FileConverterPlugin.self) {
        FileConverterPlugin(
          services: FileConverterServices(
            image: FileConverterFakeImageEngine(),
            media: FileConverterFakeMediaEngine(),
            document: FileConverterFakeDocumentEngine(),
            workspace: workspace,
            clock: .system,
            reveal: { _ in }
          )
        )
      }
      hub.plugins.setEnabled(true, for: FileConverterPlugin.manifest.id)

      let plugin = try #require(
        hub.plugins.activePlugin(FileConverterPlugin.manifest.id) as? FileConverterPlugin)
      let model = try #require(plugin.model)

      let batchOne = try files.make([("photo-one.png", 1024), ("photo-two.png", 2048)])
      model.receiveDroppedFiles(batchOne)
      model.selectTarget(.jpg)
      model.convert()
      try await waitUntil { model.activeJob == nil && model.outputs.count == 2 }

      let batchTwo = try files.make([("diagram-alpha.png", 4096), ("diagram-beta.png", 8192)])
      model.receiveDroppedFiles(batchTwo)
      model.selectTarget(.webp)

      try #require(!model.stagedInputs.isEmpty)
      try #require(!model.outputs.isEmpty)

      assertFitsBounds(FileConverterView(model: model))
    }

    @Test func colorPickerQRFitsExpandedNotch() async throws {
      let fixture = try ColorPickerQRFixture()
      let model = try fixture.model()

      let colors = [
        ColorValue(red: 0.04, green: 0.52, blue: 1.0, alpha: 1),
        ColorValue(red: 0.20, green: 0.78, blue: 0.35, alpha: 1),
        ColorValue(red: 1.0, green: 0.62, blue: 0.04, alpha: 1),
        ColorValue(red: 0.69, green: 0.32, blue: 0.87, alpha: 1),
      ]
      for color in colors {
        fixture.sampler.nextColor = color
        model.pickColor()
        await fixture.awaitIdle()
      }

      await fixture.scannerState.setPayloads([
        "https://example.com/notch-hub/qr?token=abcdef0123456789"
      ])
      model.scanQR()
      try await waitUntil {
        if case .found = model.scanState { return true }
        return false
      }

      try #require(model.currentColor != nil)
      try #require(!model.recentSwatches.isEmpty)
      try #require(!model.qrResults.isEmpty)

      assertFitsBounds(ColorPickerQRView(model: model))
    }

    @Test func lanShareFitsExpandedNotch() async throws {
      let files = LayoutBoundsTempFiles()
      let server = LANShareFakeServer()
      let hub = NotchHub(store: InMemoryStore())
      try hub.plugins.register(LANSharePlugin.self) {
        LANSharePlugin(
          services: LANShareServices(
            serverFactory: { server },
            addressProvider: LANShareFakeAddressProvider([
              LANShareAddress(interfaceName: "en0", ipAddress: "192.168.100.124")
            ]),
            qrRenderer: SystemLANShareQRRenderer(),
            fileOpener: SystemLANShareFileOpener(),
            tokenGenerator: { "Zm9vYmFyYmF6cXV4ZGVtb3Rva2VuMDEyMzQ1Njc4OTBhYmNk" },
            clock: .system,
            copyToClipboard: { _ in }
          )
        )
      }
      hub.plugins.setEnabled(true, for: LANSharePlugin.manifest.id)

      let plugin = try #require(
        hub.plugins.activePlugin(LANSharePlugin.manifest.id) as? LANSharePlugin)
      let model = try #require(plugin.model)
      let sharedFile = try files.make([
        ("Very-Long-Quarterly-Presentation-With-Appendices-And-Review-Notes-2026.pdf", 4_096_000)
      ])[0]

      model.receiveDroppedFiles([sharedFile])
      let session = try #require(server.startCalls.last)
      server.emit(.ready(sessionID: session.sessionID, port: 52_817))
      try await waitUntil {
        if case .sharing = model.state { return true }
        return false
      }

      // Trigger a notice while keeping the active sharing session intact.
      let invalidDrop = try #require(URL(string: "https://example.com/not-a-local-file.pdf"))
      model.receiveDroppedFiles([invalidDrop])
      try #require(model.notice != nil)

      assertFitsBounds(LANShareView(model: model))
      model.stopSharing(reason: .userCancelled)
    }

    private func assertFitsBounds<Content: View>(
      _ view: Content,
      sourceLocation: SourceLocation = #_sourceLocation
    ) {
      let controller = NSHostingController(rootView: view)
      let size = controller.sizeThatFits(in: Self.bounds)
      #expect(
        size.width <= Self.bounds.width + Self.tolerance,
        "View width \(size.width) exceeded notch bound \(Self.bounds.width)",
        sourceLocation: sourceLocation
      )
      #expect(
        size.height <= Self.bounds.height + Self.tolerance,
        "View height \(size.height) exceeded notch bound \(Self.bounds.height)",
        sourceLocation: sourceLocation
      )
      #expect(size.width > 0 && size.height > 0, sourceLocation: sourceLocation)
    }
  }

  @MainActor
  private final class LayoutBoundsTempFiles {
    private let folder = FileManager.default.temporaryDirectory
      .appending(path: "NotchHubLayoutBounds-\(UUID().uuidString)", directoryHint: .isDirectory)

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
