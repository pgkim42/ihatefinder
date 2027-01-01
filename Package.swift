// swift-tools-version:6.0
import PackageDescription

let strict: [SwiftSetting] = [.unsafeFlags(["-warnings-as-errors"])]

let package = Package(
    name: "IHateFinder",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "IHateFinder", targets: ["IHateFinder"])
    ],
    targets: [
        .target(name: "IHateFinderCore", swiftSettings: strict),
        .executableTarget(
            name: "IHateFinder",
            dependencies: ["IHateFinderCore"],
            swiftSettings: strict,
            linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("Quartz")]
        ),
        .target(name: "SafetySupport", path: "Tests/SafetySupport", swiftSettings: strict),
        .testTarget(name: "IHateFinderCoreTests", dependencies: ["IHateFinderCore", "SafetySupport"], swiftSettings: strict),
        .testTarget(name: "IHateFinderTests", dependencies: ["IHateFinder", "IHateFinderCore", "SafetySupport"], swiftSettings: strict),
    ]
)
