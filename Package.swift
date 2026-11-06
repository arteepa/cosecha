// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Cosecha",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Cosecha",
            path: "Sources/Cosecha",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .testTarget(
            name: "CosechaTests",
            dependencies: ["Cosecha"],
            path: "Tests/CosechaTests"
        ),
    ],
    swiftLanguageModes: [.v5]
)
