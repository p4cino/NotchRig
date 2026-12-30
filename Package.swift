// swift-tools-version: 6.2
import PackageDescription

let swiftSettings: [SwiftSetting] = [
  .swiftLanguageMode(.v6),
  .enableUpcomingFeature("ExistentialAny"),
  .treatAllWarnings(as: .error),
]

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

/// Explicit, alphabetically sorted list of all 48 built-in plugins (excluding shared libraries
/// `PluginKeychain` and `PluginMediaCore`). Verified by `PackageManifestCoverageTests`.
let pluginNames: [String] = [
  "PluginAIAgents",
  "PluginAIQuota",
  "PluginAppleMusic",
  "PluginAudioOutput",
  "PluginAudioWaveform",
  "PluginBattery",
  "PluginBluetoothBattery",
  "PluginBookmarks",
  "PluginCalendar",
  "PluginCameraMirror",
  "PluginCleaningLock",
  "PluginClipboardOCR",
  "PluginCloudUpload",
  "PluginColorPickerQR",
  "PluginDisks",
  "PluginDownloadsActivity",
  "PluginEqualizer",
  "PluginEyeBreak",
  "PluginFileConverter",
  "PluginFileShelf",
  "PluginGitPRMonitor",
  "PluginHardwareAlerts",
  "PluginJira",
  "PluginKeepAwake",
  "PluginLANShare",
  "PluginLauncher",
  "PluginLocalAPI",
  "PluginLyrics",
  "PluginMeetingStatus",
  "PluginMicMute",
  "PluginNotchTerminal",
  "PluginNotifications",
  "PluginPerAppAudio",
  "PluginQuickCalc",
  "PluginShortcuts",
  "PluginSlack",
  "PluginSpotify",
  "PluginSystemHUD",
  "PluginSystemMonitor",
  "PluginTasksPlanner",
  "PluginTeleprompter",
  "PluginTimers",
  "PluginTranslate",
  "PluginVoiceCapture",
  "PluginWeather",
  "PluginWindowSnapping",
  "PluginWorktreeOpenSpec",
  "PluginYouTubeMusic",
]

let plugins: [Target.Dependency] = pluginNames.map { .byName(name: $0) }

let mediaPlugins: [Target.Dependency] = [
  "PluginAppleMusic",
  "PluginAudioOutput",
  "PluginAudioWaveform",
  "PluginEqualizer",
  "PluginLyrics",
  "PluginPerAppAudio",
  "PluginSpotify",
  "PluginYouTubeMusic",
]

let devPlugins: [Target.Dependency] = [
  "PluginAIAgents",
  "PluginAIQuota",
  "PluginGitPRMonitor",
  "PluginJira",
  "PluginNotchTerminal",
  "PluginWorktreeOpenSpec",
]

let systemPlugins: [Target.Dependency] = [
  "PluginBattery",
  "PluginBluetoothBattery",
  "PluginCameraMirror",
  "PluginCleaningLock",
  "PluginDisks",
  "PluginEyeBreak",
  "PluginHardwareAlerts",
  "PluginKeepAwake",
  "PluginMeetingStatus",
  "PluginMicMute",
  "PluginNotifications",
  "PluginSlack",
  "PluginSystemHUD",
  "PluginSystemMonitor",
  "PluginTeleprompter",
  "PluginWindowSnapping",
]

let utilityPlugins: [Target.Dependency] = [
  "PluginBookmarks",
  "PluginCalendar",
  "PluginClipboardOCR",
  "PluginCloudUpload",
  "PluginColorPickerQR",
  "PluginDownloadsActivity",
  "PluginFileConverter",
  "PluginFileShelf",
  "PluginLANShare",
  "PluginLauncher",
  "PluginLocalAPI",
  "PluginQuickCalc",
  "PluginShortcuts",
  "PluginTasksPlanner",
  "PluginTimers",
  "PluginTranslate",
  "PluginVoiceCapture",
  "PluginWeather",
]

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
  name: "NotchRig",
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
    .target(
      name: "NotchTestSupport",
      dependencies: ["NotchCore", "NotchPluginSDK"],
      path: "Tests/NotchTestSupport",
      swiftSettings: swiftSettings
    ),
    .target(
      name: "DevHubTestSupport",
      dependencies: ["DevHubCore", "NotchTestSupport"],
      path: "Tests/DevHubTestSupport",
      swiftSettings: swiftSettings
    ),
    .testTarget(
      name: "NotchCoreTests",
      dependencies: [
        "DevHubCore", "MacInputPanelCore", "NotchCore", "NotchHTTP", "NotchPluginSDK",
        "NotchSHA256", "NotchTestSupport", "OAuthLoopback", "PluginKeychain", "ProcessSpawn",
      ],
      path: "Tests/NotchCoreTests",
      swiftSettings: swiftSettings
    ),
    .testTarget(
      name: "MediaPluginTests",
      dependencies: [
        "CoreAudioTapCore", "MacInputPanelCore", "NotchCore", "NotchHTTP", "NotchPluginSDK",
        "NotchSHA256", "NotchTestSupport", "OAuthLoopback", "PluginKeychain", "PluginMediaCore",
        "ProcessSpawn",
      ] + mediaPlugins,
      path: "Tests/MediaPluginTests",
      swiftSettings: swiftSettings
    ),
    .testTarget(
      name: "DevPluginTests",
      dependencies: [
        "DevHubCore", "DevHubTestSupport", "MacInputPanelCore", "NotchCore", "NotchHTTP",
        "NotchPluginSDK", "NotchTestSupport", "PluginKeychain", "ProcessSpawn",
      ] + devPlugins,
      path: "Tests/DevPluginTests",
      swiftSettings: swiftSettings
    ),
    .testTarget(
      name: "SystemPluginTests",
      dependencies: [
        "CallActivityCore", "DevHubCore", "DevHubTestSupport", "MacInputPanelCore", "NotchCore",
        "NotchHTTP", "NotchPluginSDK", "NotchTestSupport", "PluginKeychain",
      ] + systemPlugins,
      path: "Tests/SystemPluginTests",
      swiftSettings: swiftSettings
    ),
    .testTarget(
      name: "UtilityPluginTests",
      dependencies: [
        "MacInputPanelCore", "NotchCore", "NotchHTTP", "NotchPluginSDK", "NotchSHA256",
        "NotchTestSupport", "OAuthLoopback", "PluginKeychain", "ProcessSpawn",
      ] + utilityPlugins,
      path: "Tests/UtilityPluginTests",
      swiftSettings: swiftSettings
    ),
    .testTarget(
      name: "NotchIntegrationTests",
      dependencies: [
        "CallActivityCore", "CoreAudioTapCore", "DevHubCore", "DevHubTestSupport",
        "MacInputPanelCore", "NotchCore", "NotchHTTP", "NotchPluginSDK", "NotchSHA256",
        "NotchTestSupport", "OAuthLoopback", "PluginKeychain", "PluginMediaCore", "ProcessSpawn",
        "VoiceCaptureWiring",
      ] + plugins,
      path: "Tests/NotchIntegrationTests",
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
  package.products.append(.executable(name: "NotchRigApp", targets: ["NotchRigApp"]))
  package.targets.append(
    .executableTarget(
      name: "NotchRigApp",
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
