#if os(macOS)
  import AppKit
  import DevHubCore
  import SwiftUI
  import Testing

  @testable import NotchCore
  @testable import PluginAppleMusic
  @testable import PluginJira
  @testable import PluginTimers

  /// Photographs the real notch window for the README. Runs only when asked to:
  ///
  ///     NOTCH_SCREENSHOTS=docs/screenshots swift test --filter ReadmeScreenshots
  ///
  /// Liquid Glass exists only in the window server, so this covers the main display for a few
  /// seconds and needs the Screen Recording permission.
  @Suite(.enabled(if: ReadmeScreenshots.folder != nil))
  @MainActor
  struct ReadmeScreenshots {
    nonisolated static let folder = ProcessInfo.processInfo.environment["NOTCH_SCREENSHOTS"]
      .map { URL(filePath: $0, directoryHint: .isDirectory) }

    @Test func capture() async throws {
      let folder = try #require(Self.folder)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let demo = try await DemoHub()
      let host = demo.hub.host
      let stage = try await NotchStage(hub: demo.hub)
      defer { stage.close() }
      let expanded = CGSize(width: 760, height: 360)

      try demo.startPomodoro()
      try await stage.capture(
        CGSize(width: 520, height: 96), to: folder.appending(path: "compact-notch.png"))

      try demo.startStopwatch()
      host.expand()
      host.selectedPlugin = TimersPlugin.manifest.id
      try await stage.capture(expanded, to: folder.appending(path: "expanded-timers.png"))

      host.selectedPlugin = AppleMusicPlugin.manifest.id
      try await stage.capture(expanded, to: folder.appending(path: "expanded-media.png"))

      try demo.resetStopwatch()
      try await demo.startAgents()
      host.selectedPlugin = JiraPlugin.manifest.id
      try await stage.capture(expanded, to: folder.appending(path: "expanded-devhub.png"))

      host.openCommandPalette()
      try await stage.capture(expanded, to: folder.appending(path: "command-palette.png"))
    }
  }

  /// The notch window as the app builds it, on a display that is told to have a camera housing and
  /// in front of a plain backdrop.
  @MainActor
  private final class NotchStage {
    private static let housing = CGSize(width: 184, height: 32)
    /// Long enough for every animation, and for artwork and tickets to load.
    private static let settlingTime = Duration.seconds(2)

    private let hub: NotchHub
    private let screen: NSScreen
    private let backdrop: NSWindow
    private let panel = NotchPanel()

    init(hub: NotchHub) async throws {
      self.hub = hub
      NSApplication.shared.setActivationPolicy(.accessory)
      NSApp.finishLaunching()
      try Self.useRetinaMode()
      try await waitUntil { NSScreen.screens.first?.backingScaleFactor == 2 }
      screen = try #require(NSScreen.screens.first)

      let level = NSWindow.Level.statusBar.rawValue
      backdrop = NSWindow(
        contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
      backdrop.isReleasedWhenClosed = false
      backdrop.level = NSWindow.Level(level + 1)
      backdrop.contentView = NSHostingView(rootView: Backdrop())
      backdrop.setFrame(screen.frame, display: true)
      backdrop.orderFrontRegardless()

      let side = (screen.frame.width - Self.housing.width) / 2
      hub.host.displays = [
        DisplayMetrics(
          id: 1, frame: screen.frame, safeAreaTop: Self.housing.height, auxiliaryLeftWidth: side,
          auxiliaryRightWidth: side, menuBarHeight: Self.housing.height, isBuiltIn: true)
      ]
      panel.level = NSWindow.Level(level + 2)
      panel.contentView = NotchSurfaceView(content: NotchHostingView(hub: hub))
      panel.setFrame(try #require(hub.presentation).canvas, display: true)
      panel.orderFrontRegardless()
      NSApp.activate()
    }

    func close() {
      panel.orderOut(nil)
      backdrop.orderOut(nil)
    }

    /// Saves the area of `size` below the middle of the display's top edge.
    func capture(_ size: CGSize, to file: URL) async throws {
      panel.acceptsKeyboard = try #require(hub.presentation).acceptsKeyboard
      if panel.acceptsKeyboard {
        panel.makeKeyAndOrderFront(nil)
      }
      try await settle()
      let x = (screen.frame.width - size.width) / 2
      try await ProcessRunner().output(
        of: ProcessCommand(
          executable: URL(filePath: "/usr/sbin/screencapture"),
          arguments: [
            "-x", "-R", "\(Int(x)),0,\(Int(size.width)),\(Int(size.height))",
            file.path(percentEncoded: false),
          ],
          environment: [:]))
      let image = try #require(NSBitmapImageRep(data: Data(contentsOf: file)))
      #expect(image.pixelsWide == Int(size.width) * 2)
    }

    /// Stands in for the event loop, which `swift test` does not run.
    private func settle() async throws {
      let end = ContinuousClock.now + Self.settlingTime
      while ContinuousClock.now < end {
        while let event = NSApp.nextEvent(
          matching: .any, until: .distantPast, inMode: .default, dequeue: true)
        {
          NSApp.sendEvent(event)
        }
        try await Task.sleep(for: .milliseconds(10))
      }
    }

    /// Lasts until the process exits.
    private static func useRetinaMode() throws {
      guard NSScreen.screens.first?.backingScaleFactor != 2 else { return }
      let display = CGMainDisplayID()
      let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
      let modes = CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode] ?? []
      for mode in modes {
        print("mode \(mode.width)x\(mode.height) px \(mode.pixelWidth)x\(mode.pixelHeight)")
      }
      let mode = try #require(
        modes.filter { $0.pixelWidth == 2 * $0.width && $0.width >= 800 }
          .max { $0.width < $1.width },
        "The display has no Retina mode")
      #expect(CGDisplaySetDisplayMode(display, mode, nil) == .success)
    }
  }

  /// Dark and colorful enough to show that glass is translucent.
  private struct Backdrop: View {
    var body: some View {
      MeshGradient(
        width: 3, height: 3,
        points: [
          [0, 0], [0.5, 0], [1, 0], [0, 0.35], [0.5, 0.3], [1, 0.4], [0, 1], [0.5, 1], [1, 1],
        ],
        colors: [
          Color(red: 0.10, green: 0.12, blue: 0.30), Color(red: 0.14, green: 0.13, blue: 0.36),
          Color(red: 0.08, green: 0.18, blue: 0.34), Color(red: 0.24, green: 0.14, blue: 0.42),
          Color(red: 0.12, green: 0.28, blue: 0.50), Color(red: 0.10, green: 0.34, blue: 0.44),
          Color(red: 0.05, green: 0.06, blue: 0.14), Color(red: 0.16, green: 0.08, blue: 0.24),
          Color(red: 0.04, green: 0.08, blue: 0.16),
        ]
      )
      .ignoresSafeArea()
    }
  }
#endif
