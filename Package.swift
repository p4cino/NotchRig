// swift-tools-version: 6.2
import Foundation
import PackageDescription

let swiftSettings: [SwiftSetting] = [
  .swiftLanguageMode(.v6),
  .enableUpcomingFeature("ExistentialAny"),
  .treatAllWarnings(as: .error),
]

/// Shared libraries whose names start with "Plugin" but that are not plugins.
let pluginLibraries: Set<String> = ["PluginKeychain", "PluginMediaCore"]

/// What a plugin needs beyond `NotchPluginSDK`. A plugin that needs nothing else is not listed.
let pluginDependencies: [String: [Target.Dependency]] = [
  "PluginAIAgents": ["DevHubCore"],
  "PluginAIQuota": ["NotchHTTP", "PluginKeychain"],
  "PluginAppleMusic": ["PluginMediaCore"],
  "PluginAudioWaveform": ["PluginMediaCore", "CoreAudioTapCore"],
  "PluginClipboardOCR": ["MacInputPanelCore", "NotchSHA256"],
  "PluginCloudUpload": ["NotchHTTP", "PluginKeychain", "OAuthLoopback"],
  "PluginEqualizer": ["PluginMediaCore", "CallActivityCore", "CoreAudioTapCore"],
  "PluginEyeBreak": ["CallActivityCore"],
  "PluginFileConverter": ["ProcessSpawn"],
  "PluginGitPRMonitor": ["DevHubCore", "NotchHTTP"],
  "PluginJira": ["DevHubCore", "NotchHTTP"],
  "PluginLauncher": ["MacInputPanelCore"],
  "PluginLyrics": ["NotchHTTP", "PluginMediaCore", "MacInputPanelCore", "NotchSHA256"],
  "PluginMeetingStatus": ["CallActivityCore"],
  "PluginMicMute": ["MacInputPanelCore"],
  "PluginNotchTerminal": ["ProcessSpawn", "MacInputPanelCore"],
  "PluginPerAppAudio": ["PluginMediaCore", "CoreAudioTapCore"],
  "PluginQuickCalc": ["MacInputPanelCore", "NotchHTTP"],
  "PluginShortcuts": ["ProcessSpawn"],
  "PluginSlack": ["NotchHTTP", "PluginKeychain"],
  "PluginSpotify": ["NotchHTTP", "PluginMediaCore", "PluginKeychain", "OAuthLoopback"],
  "PluginTasksPlanner": ["MacInputPanelCore"],
  "PluginTeleprompter": ["MacInputPanelCore"],
  "PluginTranslate": ["MacInputPanelCore"],
  "PluginVoiceCapture": ["NotchHTTP", "ProcessSpawn", "MacInputPanelCore", "NotchSHA256"],
  "PluginWeather": ["NotchHTTP"],
  "PluginWorktreeOpenSpec": ["DevHubCore"],
  "PluginYouTubeMusic": ["PluginMediaCore", "ProcessSpawn", "MacInputPanelCore"],
]

/// Built-in plugins: every folder `Sources/Plugin<Name>` that is not a shared library. Adding a
/// plugin therefore needs no edit here, which keeps parallel branches from conflicting in this file.
/// Each plugin is an independent module; shared libraries stay separate from the core.
let pluginNames: [String] = {
  let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appending(path: "Sources", directoryHint: .isDirectory)
  let names =
    (try? FileManager.default.contentsOfDirectory(atPath: sources.path))?
    .filter { $0.hasPrefix("Plugin") && !pluginLibraries.contains($0) }
    .sorted() ?? []
  precondition(!names.isEmpty, "No plugin folders found in \(sources.path)")
  return names
}()

let plugins: [Target.Dependency] = pluginNames.map { .byName(name: $0) }

/// String Catalogs need `xcstringstool`, which only ships with Xcode. Elsewhere modules fall
/// back to the English text in code, so `Resources` is excluded rather than processed.
#if os(macOS)
  let localizedResources: [Resource] = [.process("Resources")]
  let localizedExcludes: [String] = []
#else
  let localizedResources: [Resource] = []
  let localizedExcludes: [String] = ["Resources"]
#endif

let pluginTargets: [Target] = pluginNames.map { name in
  .target(
    name: name, dependencies: ["NotchPluginSDK"] + (pluginDependencies[name] ?? []),
    exclude: localizedExcludes,
    resources: localizedResources,
    swiftSettings: swiftSettings)
}

let package = Package(
  name: "NotchHub",
  defaultLocalization: "en",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "NotchPluginSDK", targets: ["NotchPluginSDK"]),
    .executable(name: "notchctl", targets: ["NotchCTL"]),
  ],
  targets: [
    .target(name: "NotchPluginSDK", swiftSettings: swiftSettings),
    .target(name: "NotchSHA256", swiftSettings: swiftSettings),
    .target(name: "CallActivityCore", swiftSettings: swiftSettings),
    .target(name: "CoreAudioTapCore", swiftSettings: swiftSettings),
    .target(name: "MacInputPanelCore", swiftSettings: swiftSettings),
    .target(name: "NotchHTTP", swiftSettings: swiftSettings),
    .target(name: "ProcessSpawn", swiftSettings: swiftSettings),
    .target(
      name: "NotchCore",
      dependencies: [
        "MacInputPanelCore", "NotchHTTP", "NotchPluginSDK", "NotchSHA256", "ProcessSpawn",
      ],
      exclude: localizedExcludes,
      resources: localizedResources, swiftSettings: swiftSettings),
    .target(name: "PluginKeychain", swiftSettings: swiftSettings),
    .target(
      name: "OAuthLoopback", dependencies: ["NotchSHA256"], swiftSettings: swiftSettings),
    .target(
      name: "PluginMediaCore", dependencies: ["NotchHTTP", "NotchPluginSDK"],
      exclude: localizedExcludes,
      resources: localizedResources,
      swiftSettings: swiftSettings),
    .target(name: "DevHubCore", dependencies: ["PluginKeychain"], swiftSettings: swiftSettings),
    // Voice Capture may not import the plugins it drives, so this module holds the wiring that
    // needs them (the dispatcher, its command-key routes and the AI Agents handoff). It exists so
    // that tests can import that wiring: the app target is not importable.
    .target(
      name: "VoiceCaptureWiring",
      dependencies: [
        "DevHubCore", "NotchCore", "NotchPluginSDK", "PluginBookmarks", "PluginKeepAwake",
        "PluginTasksPlanner", "PluginTimers", "PluginVoiceCapture",
      ],
      swiftSettings: swiftSettings),
  ] + pluginTargets + [
    .executableTarget(
      name: "NotchCTL",
      dependencies: ["PluginLocalAPI"],
      swiftSettings: swiftSettings
    ),
    .testTarget(
      name: "NotchCoreTests",
      dependencies: [
        "CallActivityCore", "CoreAudioTapCore", "DevHubCore", "MacInputPanelCore", "NotchCore",
        "NotchHTTP", "NotchPluginSDK", "NotchSHA256",
        "OAuthLoopback", "PluginKeychain", "PluginMediaCore", "ProcessSpawn", "VoiceCaptureWiring",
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
        "VoiceCaptureWiring",
        .product(name: "Sparkle", package: "Sparkle"),
      ] + plugins,
      resources: [.process("Resources")],
      swiftSettings: swiftSettings
    )
  )
#endif
