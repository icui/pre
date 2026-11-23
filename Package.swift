// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Pre",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .executable(name: "Pre", targets: ["Pre"]),
        .library(name: "EditorCore", targets: ["EditorCore"])
    ],
    targets: [
        .target(name: "EditorCore", path: "Sources/EditorCore"),
        .executableTarget(
            name: "Pre",
            dependencies: ["EditorCore"],
            path: "Sources/Pre"
        ),
        .testTarget(
            name: "EditorCoreTests",
            dependencies: ["EditorCore"],
            resources: [.copy("Fixtures")]
        )
    ]
)
