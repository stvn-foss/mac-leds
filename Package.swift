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
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .executableTarget(
            name: "LedsHelper",
            dependencies: ["LedsCore"]
        ),
        .executableTarget(
            name: "Leds",
            dependencies: ["LedsCore"],
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("ServiceManagement")]
        ),
    ]
)
