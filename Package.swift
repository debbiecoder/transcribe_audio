// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Transcriber",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "TranscriptionCore"),
        .target(
            name: "TranscriberWebCore",
            dependencies: ["TranscriptionCore"],
            resources: [.copy("web")]
        ),
        .executableTarget(
            name: "Transcriber",
            dependencies: ["TranscriptionCore", "TranscriberWebCore"]
        ),
        .executableTarget(
            name: "TranscriberWeb",
            dependencies: ["TranscriptionCore", "TranscriberWebCore"]
        ),
        .testTarget(name: "TranscriptionCoreTests", dependencies: ["TranscriptionCore"]),
    ],
    swiftLanguageModes: [.v5]
)
