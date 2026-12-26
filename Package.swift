// swift-tools-version: 6.2
import PackageDescription

let swiftSettings: [SwiftSetting] = [
  .swiftLanguageMode(.v6),
  .enableUpcomingFeature("ExistentialAny"),
  .treatAllWarnings(as: .error),
]

/// Built-in plugins. Each is an independent module; shared libraries stay separate from the core.
let plugins: [Target.Dependency] = [
  "PluginTimers", "PluginFileShelf", "PluginCalendar", "PluginClipboardOCR", "PluginSpotify",
  "PluginAppleMusic", "PluginYouTubeMusic", "PluginLyrics", "PluginJira", "PluginWorktreeOpenSpec",
  "PluginAIAgents", "PluginCameraMirror", "PluginMicMute", "PluginSystemHUD", "PluginKeepAwake",
  "PluginBattery", "PluginGitPRMonitor", "PluginBluetoothBattery", "PluginAIQuota",
  "PluginSystemMonitor", "PluginHardwareAlerts", "PluginAudioOutput", "PluginAudioWaveform",
]

let package = Package(
  name: "NotchHub",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "NotchPluginSDK", targets: ["NotchPluginSDK"])
  ],
  targets: [
    .target(name: "NotchPluginSDK", swiftSettings: swiftSettings),
    .target(name: "NotchCore", dependencies: ["NotchPluginSDK"], swiftSettings: swiftSettings),
    .target(
      name: "PluginFileShelf", dependencies: ["NotchPluginSDK"], swiftSettings: swiftSettings),
    .target(name: "PluginTimers", dependencies: ["NotchPluginSDK"], swiftSettings: swiftSettings),
    .target(name: "PluginCalendar", dependencies: ["NotchPluginSDK"], swiftSettings: swiftSettings),
    .target(
      name: "PluginClipboardOCR", dependencies: ["NotchPluginSDK"], swiftSettings: swiftSettings),
    .target(
      name: "PluginCameraMirror", dependencies: ["NotchPluginSDK"], swiftSettings: swiftSettings),
    .target(name: "PluginMicMute", dependencies: ["NotchPluginSDK"], swiftSettings: swiftSettings),
    .target(
      name: "PluginSystemHUD", dependencies: ["NotchPluginSDK"], swiftSettings: swiftSettings),
    .target(
      name: "PluginKeepAwake", dependencies: ["NotchPluginSDK"], swiftSettings: swiftSettings),
    .target(name: "PluginBattery", dependencies: ["NotchPluginSDK"], swiftSettings: swiftSettings),
    .target(
      name: "PluginBluetoothBattery", dependencies: ["NotchPluginSDK"],
      swiftSettings: swiftSettings),
    .target(
      name: "PluginSystemMonitor", dependencies: ["NotchPluginSDK"], swiftSettings: swiftSettings),
    .target(
      name: "PluginHardwareAlerts", dependencies: ["NotchPluginSDK"], swiftSettings: swiftSettings),
    .target(
      name: "PluginMediaCore",
      dependencies: ["NotchPluginSDK"],
      swiftSettings: swiftSettings
    ),
    .target(
      name: "PluginSpotify",
      dependencies: ["NotchPluginSDK", "PluginMediaCore"],
      swiftSettings: swiftSettings
    ),
    .target(
      name: "PluginAppleMusic",
      dependencies: ["NotchPluginSDK", "PluginMediaCore"],
      swiftSettings: swiftSettings
    ),
    .target(
      name: "PluginYouTubeMusic",
      dependencies: ["NotchPluginSDK", "PluginMediaCore"],
      swiftSettings: swiftSettings
    ),
    .target(
      name: "PluginLyrics",
      dependencies: ["NotchPluginSDK", "PluginMediaCore"],
      swiftSettings: swiftSettings
    ),
    .target(
      name: "PluginAudioOutput", dependencies: ["NotchPluginSDK"], swiftSettings: swiftSettings),
    .target(
      name: "PluginAudioWaveform",
      dependencies: ["NotchPluginSDK", "PluginMediaCore"],
      swiftSettings: swiftSettings
    ),
    .target(name: "PluginKeychain", swiftSettings: swiftSettings),
    .target(name: "DevHubCore", dependencies: ["PluginKeychain"], swiftSettings: swiftSettings),
    .target(
      name: "PluginJira", dependencies: ["DevHubCore", "NotchPluginSDK"],
      swiftSettings: swiftSettings),
    .target(
      name: "PluginWorktreeOpenSpec", dependencies: ["DevHubCore", "NotchPluginSDK"],
      swiftSettings: swiftSettings),
    .target(
      name: "PluginAIAgents", dependencies: ["DevHubCore", "NotchPluginSDK"],
      swiftSettings: swiftSettings),
    .target(
      name: "PluginGitPRMonitor", dependencies: ["DevHubCore", "NotchPluginSDK"],
      swiftSettings: swiftSettings),
    .target(
      name: "PluginAIQuota", dependencies: ["NotchPluginSDK", "PluginKeychain"],
      swiftSettings: swiftSettings),
    .testTarget(
      name: "NotchCoreTests",
      dependencies: [
        "DevHubCore", "NotchCore", "NotchPluginSDK", "PluginKeychain", "PluginMediaCore",
      ] + plugins,
      swiftSettings: swiftSettings
    ),
  ]
)

// The app target is AppKit/SwiftUI only; leaving it out elsewhere keeps `swift build` and
// `swift test` green on Linux without a stub entry point.
#if os(macOS)
  package.dependencies.append(
    .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.1")
  )
  package.products.append(.executable(name: "NotchHubApp", targets: ["NotchHubApp"]))
  package.targets.append(
    .executableTarget(
      name: "NotchHubApp",
      dependencies: [
        "DevHubCore",
        "NotchCore",
        "NotchPluginSDK",
        "PluginMediaCore",
        .product(name: "Sparkle", package: "Sparkle"),
      ] + plugins,
      swiftSettings: swiftSettings
    )
  )
#endif
