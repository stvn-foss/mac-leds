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
        // Swift Testing ships with the Command Line Tools (Swift 6+), so
        // `swift test` needs no Xcode. LedsHelper is a dependency so its
        // binary is built next to the tests, which run it as a child process.
        .testTarget(
            name: "LedsCoreTests",
            dependencies: ["LedsCore", "LedsHelper"]
        ),
    ]
)
