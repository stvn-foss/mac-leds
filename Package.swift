// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Leds",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "LedsCore", targets: ["LedsCore"]),
    ],
    targets: [
        .target(
            name: "LedsCore",
            linkerSettings: [.linkedFramework("IOKit")]
        ),
    ]
)
