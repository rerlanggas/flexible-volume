// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FlexibleVolume",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(
            name: "FlexibleVolume",
            targets: ["FlexibleVolume"]
        )
    ],
    targets: [
        .target(
            name: "FlexibleVolumeCore",
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AppKit"),
                .linkedFramework("Accelerate")
            ]
        ),
        .executableTarget(
            name: "FlexibleVolume",
            dependencies: ["FlexibleVolumeCore"],
            swiftSettings: [
                .defaultIsolation(MainActor.self)
            ]
        ),
        .testTarget(
            name: "FlexibleVolumeTests",
            dependencies: ["FlexibleVolumeCore"]
        )
    ]
)
