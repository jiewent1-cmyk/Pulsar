// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Pulsar",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "PulsarC", path: "Sources/PulsarC"),
        .executableTarget(
            name: "Pulsar",
            dependencies: ["PulsarC"],
            path: "Sources/Pulsar",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreWLAN"),
                .linkedFramework("AppKit"),
            ]
        ),
    ]
)
