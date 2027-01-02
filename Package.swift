// swift-tools-version: 6.4
import PackageDescription

// Embedded Git for local iPad (plan step 11): libgit2 as a static xcframework that
// scripts/build-libgit2.sh builds. scripts/build-ipad-sim.sh sets PRE_EMBEDDED_GIT=1 after building
// it; other builds leave PreGit out. SwiftPM re-evaluates the manifest when the environment
// changes, but not when a file appears or disappears, so this can't be a file check.
let libgit2Path = "build/libgit2/libgit2.xcframework"
let hasLibgit2 = Context.environment["PRE_EMBEDDED_GIT"] == "1"

let package = Package(
    name: "Pre",
    platforms: [
        .macOS(.v27),
        .iOS(.v27)
    ],
    products: [
        .executable(name: "Pre", targets: ["Pre"]),
        .executable(name: "PreiPad", targets: ["PreiPad"]),
        .executable(name: "pre-mcp", targets: ["PreMCP"]),
        .executable(name: "pre-server", targets: ["PreServerCLI"]),
        .executable(name: "pre-git-contract", targets: ["PreGitContract"]),
        .library(name: "EditorCore", targets: ["EditorCore"])
    ],
    dependencies: [
        // Vendored: the upstream package needs Xcode (plugins, Metal). See Vendor/SwiftTerm/README.md.
        .package(path: "Vendor/SwiftTerm"),
        // Embedded SSH for the iPad (plan step 23): Apple's pure-Swift SSH over Network.framework.
        .package(url: "https://github.com/apple/swift-nio-ssh.git", from: "0.15.5"),
        .package(url: "https://github.com/apple/swift-nio-transport-services.git", from: "1.28.1"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.106.1")
    ],
    targets: [
        .target(name: "PreCore"),
        .target(name: "PreExecution", dependencies: ["PreCore"]),
        // Agent CLI sessions: launch, protocols, parsers and permissions, shared by the apps and Pre Server.
        .target(name: "PreAgents", dependencies: ["PreExecution"]),
        // Local file access shared by Mac and iPad: listing, text files, folder access and bookmarks.
        .target(name: "PreFiles", dependencies: ["PreCore"]),
        // The Pre Server client both apps share: bootstrap, sessions and host profiles over any SSH transport.
        .target(name: "PreHostClient", dependencies: ["PreAgents", "PreCore"]),
        // Shared Settings › Hosts model and views (Mac and iPad).
        .target(name: "PreHostUI", dependencies: ["PreHostClient", "EditorCore", "PreWorkspaceUI"]),
        // Embedded SSH transport and the device's own key (iPad; also built on Mac for live checks).
        .target(name: "PreSSH", dependencies: [
            "PreHostClient",
            .product(name: "NIOSSH", package: "swift-nio-ssh"),
            .product(name: "NIOCore", package: "swift-nio"),
            .product(name: "NIOTransportServices", package: "swift-nio-transport-services")
        ]),
        .target(name: "EditorCore", dependencies: ["PreAgents", "PreExecution", "PreFiles", "PreHostClient"], path: "Sources/EditorCore"),
        // SwiftUI presentation both apps share: entry icons, badges, sidebar rows and pane chrome.
        .target(name: "PreWorkspaceUI", dependencies: ["EditorCore"]),
        .executableTarget(
            name: "Pre",
            dependencies: ["EditorCore", "PreHostUI", "PreWorkspaceUI", .product(name: "SwiftTerm", package: "SwiftTerm")],
            path: "Sources/Pre"
        ),
        .executableTarget(
            name: "PreiPad",
            dependencies: ["EditorCore", "PreCore", "PreFiles", "PreHostClient", "PreHostUI", "PreSSH", "PreWorkspaceUI",
                           .product(name: "SwiftTerm", package: "SwiftTerm")] + (hasLibgit2 ? ["PreGit"] : []),
            path: "Sources/PreiPad"
        ),
        .executableTarget(name: "PreMCP", dependencies: ["EditorCore"], path: "Sources/PreMCP"),
        // The Git contract harness (plan step 26): host Git always, embedded Git when libgit2 is built in.
        // A define rather than canImport, which also finds a PreGit module left in .build by an earlier embedded build.
        .executableTarget(name: "PreGitContract", dependencies: ["EditorCore"] + (hasLibgit2 ? ["PreGit"] : []),
                          path: "Sources/PreGitContract",
                          swiftSettings: hasLibgit2 ? [.define("PRE_EMBEDDED_GIT")] : []),
        // Per-user execution owner behind a private Unix socket, and the stdio bridge SSH runs.
        .target(name: "PreServer", dependencies: ["PreAgents", "PreExecution"]),
        .executableTarget(name: "PreServerCLI", dependencies: ["PreCore", "PreServer"], path: "Sources/PreServerCLI"),
        .testTarget(
            name: "EditorCoreTests",
            dependencies: ["EditorCore", "PreAgents", "PreExecution", "PreFiles", "PreHostUI", "PreServer", "PreSSH", "PreWorkspaceUI"],
            resources: [.copy("Fixtures")]
        )
    ]
)

if hasLibgit2 {
    package.targets += [
        .binaryTarget(name: "libgit2", path: libgit2Path),
        .target(name: "PreGitShim", dependencies: ["libgit2"]),
        .target(name: "PreGit", dependencies: ["libgit2", "PreGitShim", "EditorCore", "PreHostClient", "PreSSH"]),
        // Prototype check of Git over the embedded SSH client; see docs/TEMPORARY.md.
        .executableTarget(name: "PreGitSSHProbe", dependencies: ["PreGit", "PreHostClient", "PreSSH"])
    ]
}
