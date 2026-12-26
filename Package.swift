// swift-tools-version: 6.2
import PackageDescription

let swiftSettings: [SwiftSetting] = [
  .swiftLanguageMode(.v6),
  .enableUpcomingFeature("ExistentialAny"),
  .treatAllWarnings(as: .error),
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
    .target(name: "PluginTimers", dependencies: ["NotchPluginSDK"], swiftSettings: swiftSettings),
    .target(name: "PluginCalendar", dependencies: ["NotchPluginSDK"], swiftSettings: swiftSettings),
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
    .testTarget(
      name: "NotchCoreTests",
      dependencies: [
        "NotchCore", "NotchPluginSDK", "PluginCalendar", "PluginTimers", "PluginMediaCore",
        "PluginSpotify", "PluginAppleMusic",
      ],
      swiftSettings: swiftSettings
    ),
  ]
)

// The app target is AppKit/SwiftUI only; leaving it out elsewhere keeps `swift build` and
// `swift test` green on Linux without a stub entry point.
#if os(macOS)
  package.products.append(.executable(name: "NotchHubApp", targets: ["NotchHubApp"]))
  package.targets.append(
    .executableTarget(
      name: "NotchHubApp",
      dependencies: [
        "NotchCore", "NotchPluginSDK", "PluginCalendar", "PluginTimers", "PluginMediaCore",
        "PluginSpotify", "PluginAppleMusic",
      ],
      swiftSettings: swiftSettings
    )
  )
#endif
