// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Transcriber",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "TranscriptionCore"),
        .executableTarget(name: "Transcriber", dependencies: ["TranscriptionCore"]),
        .testTarget(name: "TranscriptionCoreTests", dependencies: ["TranscriptionCore"]),
    ],
    swiftLanguageModes: [.v5]
)
