// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Pre",
    platforms: [
        .macOS(.v26),
        .iOS(.v26)
    ],
    products: [
        .executable(name: "Pre", targets: ["Pre"]),
        .executable(name: "PreiPad", targets: ["PreiPad"]),
        .executable(name: "pre-mcp", targets: ["PreMCP"]),
        .executable(name: "pre-host-probe", targets: ["PreHostProbe"]),
        .executable(name: "pre-server", targets: ["PreServerCLI"]),
        .library(name: "EditorCore", targets: ["EditorCore"])
    ],
    dependencies: [
        // Vendored: the upstream package needs Xcode (plugins, Metal). See Vendor/SwiftTerm/README.md.
        .package(path: "Vendor/SwiftTerm")
    ],
    targets: [
        .target(name: "PreCore"),
        .target(name: "PreExecution", dependencies: ["PreCore"]),
        // Local file access shared by Mac and iPad: listing, text files, folder access and bookmarks.
        .target(name: "PreFiles", dependencies: ["PreCore"]),
        .target(name: "EditorCore", dependencies: ["PreExecution", "PreFiles"], path: "Sources/EditorCore"),
        .executableTarget(
            name: "Pre",
            dependencies: ["EditorCore", .product(name: "SwiftTerm", package: "SwiftTerm")],
            path: "Sources/Pre"
        ),
        .executableTarget(
            name: "PreiPad",
            dependencies: ["PreCore", "PreFiles"],
            path: "Sources/PreiPad"
        ),
        .executableTarget(name: "PreMCP", dependencies: ["EditorCore"], path: "Sources/PreMCP"),
        .executableTarget(name: "PreHostProbe", dependencies: ["PreExecution"], path: "Sources/PreHostProbe"),
        // Per-user execution owner behind a private Unix socket, and the stdio bridge SSH runs.
        .target(name: "PreServer", dependencies: ["PreExecution"]),
        .executableTarget(name: "PreServerCLI", dependencies: ["PreCore", "PreServer"], path: "Sources/PreServerCLI"),
        .testTarget(
            name: "EditorCoreTests",
            dependencies: ["EditorCore", "PreExecution", "PreFiles", "PreServer"],
            resources: [.copy("Fixtures")]
        )
    ]
)
