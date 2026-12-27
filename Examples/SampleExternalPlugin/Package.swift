// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "SampleExternalPlugin",
  platforms: [.macOS(.v26)],
  products: [
    .executable(name: "SampleExternalPlugin", targets: ["SampleExternalPlugin"])
  ],
  targets: [
    .executableTarget(
      name: "SampleExternalPlugin",
      swiftSettings: [
        .swiftLanguageMode(.v6),
        .enableUpcomingFeature("ExistentialAny"),
        .treatAllWarnings(as: .error),
      ]
    )
  ]
)
