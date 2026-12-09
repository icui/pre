import Foundation

/// Fixed commands offered whenever one marker file exists (Swift packages, Cargo, Go).
public struct MarkerTaskProvider: TaskProvider {
    public let id: String
    public let marker: String
    /// Each entry is a command followed by its arguments.
    public let commands: [[String]]

    public init(id: String, marker: String, commands: [[String]]) {
        self.id = id
        self.marker = marker
        self.commands = commands
    }

    public var markerFiles: Set<String> { [marker] }

    public func detect(in folder: TaskDetectionFolder) -> [TaskDefinition] {
        guard folder.exists(marker) else { return [] }
        return commands.compactMap { command in
            command.first.map { TaskDefinition.detected($0, Array(command.dropFirst())) }
        }
    }
}

/// `package.json` scripts, run with the package manager whose lockfile is present (npm by default).
public struct PackageScriptsTaskProvider: TaskProvider {
    public init() {}

    public let id = "package-json"

    private static let lockfiles: [(file: String, manager: String)] = [
        ("pnpm-lock.yaml", "pnpm"), ("yarn.lock", "yarn"), ("bun.lock", "bun"), ("bun.lockb", "bun"),
    ]

    public var markerFiles: Set<String> {
        Set(["package.json"] + Self.lockfiles.map(\.file))
    }

    public func detect(in folder: TaskDetectionFolder) -> [TaskDefinition] {
        guard let data = folder.data("package.json") else { return [] }
        let manager = Self.lockfiles.first { folder.exists($0.file) }?.manager ?? "npm"
        return Self.scripts(data).map { TaskDefinition.detected(manager, ["run", $0]) }
    }

    /// Script names in the order they appear in the file.
    static func scripts(_ data: Data) -> [String] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let scripts = object["scripts"] as? [String: Any] else { return [] }
        let text = String(data: data, encoding: .utf8) ?? ""
        return scripts.keys.sorted { lhs, rhs in
            switch (text.range(of: "\"\(lhs)\""), text.range(of: "\"\(rhs)\"")) {
            case let (l?, r?): l.lowerBound < r.lowerBound
            default: lhs < rhs
            }
        }
    }
}

/// `make` plus one task per explicit Makefile target.
public struct MakefileTaskProvider: TaskProvider {
    public init() {}

    public let id = "make"

    /// GNU make's lookup order.
    private static let names = ["GNUmakefile", "makefile", "Makefile"]

    public var markerFiles: Set<String> { Set(Self.names) }

    public func detect(in folder: TaskDetectionFolder) -> [TaskDefinition] {
        guard let name = Self.names.first(where: folder.exists), let text = folder.text(name) else { return [] }
        return [.detected("make")] + Self.targets(text).map { .detected("make", [$0]) }
    }

    /// Explicit target names, skipping special (`.PHONY`), pattern (`%`) and variable (`$`)
    /// targets and variable assignments (`:=`, `::=`).
    static func targets(_ text: String) -> [String] {
        var targets: [String] = []
        var seen: Set<String> = []
        for line in text.components(separatedBy: .newlines) {
            guard let first = line.first, first != "\t", first != " ", first != "#" else { continue }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let rest = line[line.index(after: colon)...]
            if rest.hasPrefix("=") || rest.hasPrefix(":=") { continue }
            let head = line[..<colon]
            if head.contains("=") { continue }
            for name in head.split(whereSeparator: \.isWhitespace).map(String.init) {
                guard !name.hasPrefix("."), !name.contains("%"), !name.contains("$") else { continue }
                if seen.insert(name).inserted { targets.append(name) }
            }
        }
        return targets
    }
}

/// CMake presets when the project has them, otherwise configure, build and test in `build/`.
public struct CMakeTaskProvider: TaskProvider {
    public init() {}

    public let id = "cmake"
    public static let buildDirectory = "build"

    private static let presetFiles = ["CMakePresets.json", "CMakeUserPresets.json"]

    public var markerFiles: Set<String> { Set(["CMakeLists.txt"] + Self.presetFiles) }

    public func detect(in folder: TaskDetectionFolder) -> [TaskDefinition] {
        guard folder.exists("CMakeLists.txt") else { return [] }
        let presets = Self.presetFiles.compactMap(folder.data).map(Self.presets)
        let configure = presets.flatMap { $0["configurePresets"] ?? [] }
        let build = presets.flatMap { $0["buildPresets"] ?? [] }
        let test = presets.flatMap { $0["testPresets"] ?? [] }
        if configure.isEmpty && build.isEmpty && test.isEmpty {
            let dir = Self.buildDirectory
            return [
                .detected("cmake", ["-S", ".", "-B", dir]),
                .detected("cmake", ["--build", dir]),
                .detected("ctest", ["--test-dir", dir]),
            ]
        }
        // A preset's `displayName` names the task, prefixed by its kind because configure,
        // build and test presets often share one display name.
        return configure.map { .detected("cmake", ["--preset", $0.name], label: $0.displayName.map { "Configure \($0)" }) }
            + build.map { .detected("cmake", ["--build", "--preset", $0.name], label: $0.displayName.map { "Build \($0)" }) }
            + test.map { .detected("ctest", ["--preset", $0.name], label: $0.displayName.map { "Test \($0)" }) }
    }

    /// Visible presets by kind (`configurePresets`, `buildPresets`, `testPresets`), with their
    /// non-empty `displayName`.
    static func presets(_ data: Data) -> [String: [(name: String, displayName: String?)]] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var result: [String: [(name: String, displayName: String?)]] = [:]
        for key in ["configurePresets", "buildPresets", "testPresets"] {
            result[key] = (object[key] as? [[String: Any]] ?? []).compactMap { preset in
                guard (preset["hidden"] as? Bool) != true, let name = preset["name"] as? String else { return nil }
                let displayName = (preset["displayName"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return (name, displayName?.isEmpty == false ? displayName : nil)
            }
        }
        return result
    }
}
