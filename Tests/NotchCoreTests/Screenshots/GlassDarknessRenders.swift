#if os(macOS)
  import AppKit
  import NotchPluginSDK
  import SwiftUI
  import Testing

  @testable import NotchCore
  @testable import PluginAppleMusic
  @testable import PluginCalendar
  @testable import PluginSystemMonitor
  @testable import PluginTimers

  private let glassDarknessFolder = ProcessInfo.processInfo.environment["NOTCH_GLASS_RENDERS"]
    .map { URL(filePath: $0, directoryHint: .isDirectory) }

  /// Renders the glass notch at several darkness values over light and dark wallpapers, to judge
  /// the look and the legibility of white text. Runs only when asked to:
  ///
  ///     NOTCH_GLASS_RENDERS=<folder> swift test --filter GlassDarknessRenders
  ///
  /// Like `ReadmeScreenshots`, it covers the main display and needs Screen Recording permission.
  @Suite(.enabled(if: glassDarknessFolder != nil))
  @MainActor
  struct GlassDarknessRenders {
    private static let darkness = [0.0, 0.5, 1.0]

    @Test func capture() async throws {
      let folder = try #require(glassDarknessFolder)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let demo = try await DemoHub()
      let stage = try await NotchStage(hub: demo.hub)
      defer { stage.close() }
      let host = demo.hub.host
      let expanded = CGSize(width: 760, height: 360)
      try demo.startStopwatch()
      host.expand()

      for wallpaper in GlassDarknessWallpaper.allCases {
        stage.setWallpaper(wallpaper)
        for darkness in Self.darkness {
          demo.hub.settings.values.glassDarkness = darkness
          let tag = "\(wallpaper.rawValue)-\(Int(darkness * 100))"
          host.selectedPlugin = TimersPlugin.manifest.id
          try await stage.capture(expanded, to: folder.appending(path: "timers-\(tag).png"))
          host.selectedPlugin = CalendarPlugin.manifest.id
          try await stage.capture(expanded, to: folder.appending(path: "calendar-\(tag).png"))
          host.selectedPlugin = AppleMusicPlugin.manifest.id
          try await stage.capture(expanded, to: folder.appending(path: "media-\(tag).png"))
          host.selectedPlugin = SystemMonitorPlugin.manifest.id
          try await stage.capture(expanded, to: folder.appending(path: "monitor-\(tag).png"))
        }
      }

      // The compact notch is black in both themes, and the Command Palette is glass. The palette
      // comes last, because it keeps the keyboard focus.
      demo.hub.settings.values.glassDarkness = NotchGlassStyle.defaultDarkness
      host.collapse()
      for wallpaper in GlassDarknessWallpaper.allCases {
        stage.setWallpaper(wallpaper)
        try await stage.capture(
          CGSize(width: 520, height: 96),
          to: folder.appending(path: "compact-\(wallpaper.rawValue).png"))
      }
      host.openCommandPalette()
      for (index, wallpaper) in GlassDarknessWallpaper.allCases.enumerated() {
        stage.setWallpaper(wallpaper)
        try await stage.capture(
          expanded, typing: index == 0 ? "app" : nil,
          to: folder.appending(path: "palette-\(wallpaper.rawValue).png"))
      }
    }
  }
#endif
