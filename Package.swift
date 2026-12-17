// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Leds",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Leds", targets: ["Leds"]),
        .executable(name: "LedsHelper", targets: ["LedsHelper"]),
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
        // Fake helper, fans, AppleScript and login items for the test targets
        // only, so the shipped app carries no fake-system switch.
        .target(
            name: "LedsTestSupport",
            dependencies: ["LedsCore"],
            path: "Tests/LedsTestSupport"
        ),
        // UI tests drive the real scenes, so they run as an app, not under
        // `swift test`: scripts/uitest.sh.
        .executableTarget(
            name: "LedsUITests",
            dependencies: ["LedsCore", "LedsUI", "LedsTestSupport"],
            path: "Tests/LedsUITests",
            linkerSettings: [.linkedFramework("ServiceManagement")]
        ),
        // Swift Testing ships with the Command Line Tools (Swift 6+), so
        // `swift test` needs no Xcode. LedsHelper is a dependency so its
        // binary is built next to the tests, which run it as a child process.
        .testTarget(
            name: "LedsCoreTests",
            dependencies: ["LedsCore", "LedsHelper", "LedsTestSupport"]
        ),
    ]
)
