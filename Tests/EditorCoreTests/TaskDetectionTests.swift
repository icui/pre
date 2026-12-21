import EditorCore
import Foundation
import Testing

@Suite("Task Detection")
struct TaskDetectionTests {
    private func folder(_ files: [String: String]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pre detect \(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, text) in files {
            try Data(text.utf8).write(to: dir.appending(path: name))
        }
        return FileNode.canonical(dir)
    }

    private func labels(_ files: [String: String]) throws -> [String] {
        let dir = try folder(files)
        defer { try? FileManager.default.removeItem(at: dir) }
        return TaskDetector.builtIn.detect(in: dir).map(\.label)
    }

    @Test("Detects Swift, Cargo and Go tasks")
    func simpleMarkers() throws {
        #expect(try labels(["Package.swift": ""]) == ["swift build", "swift test"])
        #expect(try labels(["Cargo.toml": ""]) == ["cargo build", "cargo test", "cargo run"])
        #expect(try labels(["go.mod": ""]) == ["go build ./...", "go test ./..."])
        #expect(try labels([:]).isEmpty)
    }

    @Test("package.json scripts keep file order and use the lockfile's manager")
    func packageScripts() throws {
        let json = #"{"name":"x","scripts":{"dev":"vite","build":"vite build","lint":"eslint ."}}"#
        #expect(try labels(["package.json": json]) == ["npm run dev", "npm run build", "npm run lint"])
        #expect(try labels(["package.json": json, "pnpm-lock.yaml": ""]).first == "pnpm run dev")
        #expect(try labels(["package.json": #"{"name":"x"}"#]).isEmpty)
    }

    @Test("Makefile targets skip special, pattern and variable lines")
    func makeTargets() throws {
        let text = """
        CC := clang
        FLAGS = -a:b
        .PHONY: all clean
        all: app
        app lib: main.o
        \tcc -o app main.o
        %.o: %.c
        $(OUT): x
        clean:
        """
        #expect(try labels(["Makefile": text]) == ["make", "make all", "make app", "make lib", "make clean"])
    }

    @Test("CMake uses visible presets named by displayName, or a build directory without them")
    func cmake() throws {
        #expect(try labels(["CMakeLists.txt": ""]) == [
            "cmake -S . -B build", "cmake --build build", "ctest --test-dir build",
        ])
        let presets = """
        {"version":3,
         "configurePresets":[{"name":"base","hidden":true},{"name":"debug"}],
         "buildPresets":[{"name":"debug","configurePreset":"debug"}],
         "testPresets":[{"name":"debug","configurePreset":"debug"}]}
        """
        #expect(try labels(["CMakeLists.txt": "", "CMakePresets.json": presets]) == [
            "cmake --preset debug", "cmake --build --preset debug", "ctest --preset debug",
        ])
        let named = """
        {"version":3,
         "configurePresets":[{"name":"debug","displayName":"Debug"},{"name":"release","displayName":" "}],
         "buildPresets":[{"name":"debug","displayName":"Debug","configurePreset":"debug"}],
         "testPresets":[{"name":"debug","displayName":"Debug","configurePreset":"debug"}]}
        """
        let dir = try folder(["CMakeLists.txt": "", "CMakePresets.json": named])
        defer { try? FileManager.default.removeItem(at: dir) }
        let tasks = TaskDetector.builtIn.detect(in: dir)
        #expect(tasks.map(\.label) == ["Configure Debug", "cmake --preset release", "Build Debug", "Test Debug"])
        #expect(tasks.map(\.args) == [
            ["--preset", "debug"], ["--preset", "release"], ["--build", "--preset", "debug"], ["--preset", "debug"],
        ])
    }

    @Test("A custom provider adds its tasks and marker files")
    func customProvider() throws {
        let dir = try folder(["deno.json": "{}", "Package.swift": ""])
        defer { try? FileManager.default.removeItem(at: dir) }
        let deno = MarkerTaskProvider(id: "deno", marker: "deno.json", commands: [["deno", "task", "dev"]])
        let detector = TaskDetector(providers: TaskDetector.builtIn.providers + [deno])
        #expect(detector.markerFiles.contains("deno.json"))
        #expect(detector.detect(in: dir).map(\.label) == ["swift build", "swift test", "deno task dev"])
    }

    @Test("Detected tasks need trust and lose label collisions")
    func trustAndPrecedence() {
        let root = URL(fileURLWithPath: "/tmp/ws")
        let detected = TaskDefinition(label: "swift build", command: "swift", args: ["build"], source: .detected)
        var store = TaskTrustStore()
        #expect(!store.isTrusted(detected, executable: nil, host: .thisMac, workspaceRoot: root))
        store.trust(detected, executable: nil, host: .thisMac, workspaceRoot: root)
        #expect(store.isTrusted(detected, executable: nil, host: .thisMac, workspaceRoot: root))

        let workspace = TasksLayer(source: .workspace, tasks: [
            TaskDefinition(label: "swift build", command: "swift", args: ["build", "-c", "release"]),
        ])
        let catalog = TasksCatalog(workspace: workspace, detected: [detected])
        #expect(catalog.tasks.count == 1)
        #expect(catalog.tasks.first?.source == .workspace)
    }
}
