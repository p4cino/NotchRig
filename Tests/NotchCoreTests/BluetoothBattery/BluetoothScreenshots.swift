#if os(macOS)
  import AppKit
  import DevHubCore
  import NotchPluginSDK
  import SwiftUI
  import Testing

  @testable import NotchCore
  @testable import PluginBluetoothBattery

  /// Lives outside the suite, because a macro cannot refer to the type it is attached to.
  private let folder = ProcessInfo.processInfo.environment["NOTCH_BLUETOOTH_SCREENSHOTS"]
    .map { URL(filePath: $0, directoryHint: .isDirectory) }

  /// Photographs the real notch window showing the real Bluetooth plugin, driven by fakes. Runs only
  /// when asked to:
  ///
  ///     NOTCH_BLUETOOTH_SCREENSHOTS=docs/screenshots swift test --filter BluetoothScreenshots
  ///
  /// Like `ReadmeScreenshots`, it covers the main display for a few seconds and needs the Screen
  /// Recording permission.
  @Suite(.enabled(if: folder != nil))
  @MainActor
  struct BluetoothScreenshots {
    private func makeHub(
      access: BluetoothAccess, devices: [BluetoothPeripheral], levels: [BluetoothPeripheral: Int]
    ) throws -> (NotchHub, FakeBluetoothSource, TestClock) {
      let source = FakeBluetoothSource()
      source.access = access
      source.connected = devices
      let battery = FakeBatteryReader()
      for (device, level) in levels { battery.readings[device.address] = level }
      // A clock that moves only when told to, so that no activity expires while it is photographed.
      let clock = TestClock()
      let plugin = BluetoothBatteryPlugin(
        source: source, battery: battery,
        clock: BluetoothClock(now: { clock.now }, sleep: { try await clock.sleep($0) }),
        open: { _ in })
      let hub = NotchHub(store: InMemoryStore())
      try hub.plugins.register(BluetoothBatteryPlugin.self) { plugin }
      return (hub, source, clock)
    }

    @Test func capture() async throws {
      let folder = try #require(folder)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let expanded = CGSize(width: 760, height: 360)
      let id = BluetoothBatteryPlugin.manifest.id

      // Four accessories, one of them low and one without a public battery.
      let (hub, source, clock) = try makeHub(
        access: .granted, devices: [.mouse, .keyboard, .trackpad],
        levels: [.mouse: 82, .keyboard: 15, .trackpad: 64])
      let stage = try await BluetoothStage(hub: hub)
      await settle()
      source.connect(.airPods)
      await settle()
      // The second read finds no battery for the AirPods, which is what public APIs give.
      await clock.advance(by: 3)
      try await stage.capture(
        CGSize(width: 520, height: 96), to: folder.appending(path: "compact-bluetooth.png"))
      hub.host.expand()
      hub.host.selectedPlugin = id
      try await stage.capture(expanded, to: folder.appending(path: "expanded-bluetooth.png"))
      stage.close()

      // Bluetooth access not asked for yet: the plugin is idle and offers the Connect button.
      let (idleHub, _, _) = try makeHub(access: .undetermined, devices: [], levels: [:])
      let idleStage = try await BluetoothStage(hub: idleHub)
      defer { idleStage.close() }
      idleHub.host.expand()
      idleHub.host.selectedPlugin = id
      try await idleStage.capture(
        expanded, to: folder.appending(path: "expanded-bluetooth-connect.png"))
    }
  }

  /// The notch window as the app builds it, on a display that is told to have a camera housing and
  /// in front of a plain backdrop.
  @MainActor
  private final class BluetoothStage {
    private static let housing = CGSize(width: 184, height: 32)
    /// Long enough for every animation, and for artwork and tickets to load.
    private static let settlingTime = Duration.seconds(2)

    private let hub: NotchHub
    private let screen: NSScreen
    private let backdrop: NSWindow
    private let panel = NotchPanel()

    init(hub: NotchHub) async throws {
      self.hub = hub
      // Without a trackpad, as on most build machines, scroll bars would be wide and permanent.
      UserDefaults.standard.setVolatileDomain(
        ["AppleShowScrollBars": "WhenScrolling"], forName: UserDefaults.argumentDomain)
      NSApplication.shared.setActivationPolicy(.accessory)
      Self.runEventLoop()
      try Self.useRetinaMode()
      try await waitUntil { NSScreen.screens.first?.backingScaleFactor == 2 }
      screen = try #require(NSScreen.screens.first)

      let level = NSWindow.Level.statusBar.rawValue
      backdrop = NSWindow(
        contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
      backdrop.isReleasedWhenClosed = false
      backdrop.level = NSWindow.Level(level + 1)
      backdrop.contentView = NSHostingView(rootView: BluetoothBackdrop())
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
    }

    func close() {
      panel.orderOut(nil)
      backdrop.orderOut(nil)
    }

    /// Saves the area of `size` below the middle of the display's top edge, after entering `text`
    /// in the focused field.
    func capture(_ size: CGSize, typing text: String? = nil, to file: URL) async throws {
      panel.acceptsKeyboard = try #require(hub.presentation).acceptsKeyboard
      if panel.acceptsKeyboard {
        panel.makeKeyAndOrderFront(nil)
      } else {
        // With keyboard navigation turned on, SwiftUI would draw a focus ring in the first tab.
        panel.makeFirstResponder(nil)
      }
      try await Task.sleep(for: Self.settlingTime)
      #expect(panel.isKeyWindow == panel.acceptsKeyboard)
      if let text {
        let editor = try #require(panel.firstResponder as? NSTextView)
        editor.insertText(text, replacementRange: editor.selectedRange())
        try await Task.sleep(for: Self.settlingTime)
      }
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

    /// Gives AppKit the event loop that `swift test` lacks, until the process exits. Asking for
    /// events one by one would end the process, because AppKit then stops the main run loop.
    private static func runEventLoop() {
      RunLoop.main.perform {
        MainActor.assumeIsolated { NSApp.run() }
      }
    }

    /// Lasts until the process exits.
    private static func useRetinaMode() throws {
      guard NSScreen.screens.first?.backingScaleFactor != 2 else { return }
      let display = CGMainDisplayID()
      let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
      let modes = CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode] ?? []
      let mode = try #require(
        modes.filter { $0.pixelWidth == 2 * $0.width && $0.width >= 800 }
          .max { $0.width < $1.width },
        "No Retina mode among \(modes.map { "\($0.width)x\($0.height)@\($0.pixelWidth)" })")
      #expect(CGDisplaySetDisplayMode(display, mode, nil) == .success)
    }
  }

  /// Dark and colorful enough to show that glass is translucent.
  private struct BluetoothBackdrop: View {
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
