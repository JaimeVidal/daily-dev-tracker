// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TokenMeter",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "TokenMeterCore", targets: ["TokenMeterCore"]),
        .executable(name: "TokenMeter", targets: ["TokenMeter"])
    ],
    targets: [
        .target(
            name: "TokenMeterCore",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "TokenMeter",
            dependencies: ["TokenMeterCore"]
        ),
        .executableTarget(
            name: "TokenMeterTests",
            dependencies: ["TokenMeterCore"],
            path: "Tests/TokenMeterCoreTests"
        )
    ]
)
