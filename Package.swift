// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Leds",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Leds", targets: ["Leds"]),
        .executable(name: "LedsHelper", targets: ["LedsHelper"]),
        .executable(name: "LedsUITests", targets: ["LedsUITests"]),
    ],
    targets: [
        .target(
            name: "LedsCore",
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("ServiceManagement")]
        ),
        .target(
            name: "LedsUI",
            dependencies: ["LedsCore"]
        ),
        .executableTarget(
            name: "LedsHelper",
            dependencies: ["LedsCore"]
        ),
        .executableTarget(
            name: "Leds",
            dependencies: ["LedsCore", "LedsUI"],
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("ServiceManagement")]
        ),
        // UI tests drive the real scenes, so they run as an app, not under
        // `swift test`: scripts/uitest.sh.
        .executableTarget(
            name: "LedsUITests",
            dependencies: ["LedsCore", "LedsUI"],
            path: "Tests/LedsUITests",
            linkerSettings: [.linkedFramework("ServiceManagement")]
        ),
        // Command Line Tools ship neither XCTest nor the Swift Testing macro
        // plugin, so checks run as a plain executable: `swift run LedsChecks`.
        .executableTarget(
            name: "LedsChecks",
            dependencies: ["LedsCore"]
        ),
    ]
)
