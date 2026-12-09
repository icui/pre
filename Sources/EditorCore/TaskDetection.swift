import Foundation

/// Read-only view of the main folder's top level, handed to each `TaskProvider`.
public struct TaskDetectionFolder: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    public func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appending(path: name).path)
    }

    public func data(_ name: String) -> Data? {
        try? Data(contentsOf: root.appending(path: name))
    }

    public func text(_ name: String) -> String? {
        data(name).flatMap { String(data: $0, encoding: .utf8) }
    }
}

/// One source of detected tasks, usually one build system. Providers only read files and
/// return commands for tools already installed on the Mac; Pre bundles no toolchain.
public protocol TaskProvider: Sendable {
    /// Stable identifier, such as `swift` or `cmake`.
    var id: String { get }
    /// Top-level file names whose creation, change or removal should re-run detection.
    var markerFiles: Set<String> { get }
    func detect(in folder: TaskDetectionFolder) -> [TaskDefinition]
}

extension TaskDefinition {
    /// A detected task labeled by its command line, so the label says exactly what runs,
    /// unless the build file gives it a display name.
    public static func detected(_ command: String, _ args: [String] = [], label: String? = nil) -> TaskDefinition {
        TaskDefinition(
            label: label ?? ([command] + args).joined(separator: " "),
            command: command,
            args: args,
            source: .detected
        )
    }
}

/// Runs a list of providers against the main folder. Detected tasks run repository code,
/// so they need the same first-run trust as workspace tasks (`TaskSource.requiresTrust`).
/// To add detection, append a provider: a `MarkerTaskProvider` for fixed commands, or a
/// custom `TaskProvider` that reads a build file.
public struct TaskDetector: Sendable {
    public let providers: [any TaskProvider]

    public init(providers: [any TaskProvider]) {
        self.providers = providers
    }

    public static let builtIn = TaskDetector(providers: [
        MarkerTaskProvider(id: "swift", marker: "Package.swift", commands: [
            ["swift", "build"], ["swift", "test"],
        ]),
        PackageScriptsTaskProvider(),
        MarkerTaskProvider(id: "cargo", marker: "Cargo.toml", commands: [
            ["cargo", "build"], ["cargo", "test"], ["cargo", "run"],
        ]),
        MarkerTaskProvider(id: "go", marker: "go.mod", commands: [
            ["go", "build", "./..."], ["go", "test", "./..."],
        ]),
        MakefileTaskProvider(),
        CMakeTaskProvider(),
    ])

    public var markerFiles: Set<String> {
        providers.reduce(into: Set<String>()) { $0.formUnion($1.markerFiles) }
    }

    /// Tasks from every provider in order; a later task with an earlier task's label is dropped.
    public func detect(in mainFolder: URL) -> [TaskDefinition] {
        let folder = TaskDetectionFolder(root: mainFolder)
        var seen: Set<String> = []
        return providers
            .flatMap { $0.detect(in: folder) }
            .filter { seen.insert($0.label).inserted }
    }
}
