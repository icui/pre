import Foundation
import PreFiles
import Testing
@testable import EditorCore

/// The iPad command bar's project lookup: what it lists, how it ranks, and that it stays in the project.
struct QuickOpenFileTests {
    private func project(_ body: (URL, LocalWorkspace) async throws -> Void) async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appending(path: "Project")
        for path in ["Project/a/b/c/Deep.swift", "Project/x/Same.swift", "Project/y/Same.swift",
                     "Project/out/Ignored.swift", "Project/.git/config", "outside/Secret.swift"] {
            let url = base.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        }
        try Data("out/\n".utf8).write(to: root.appending(path: ".gitignore"))
        try FileManager.default.createSymbolicLink(at: root.appending(path: "link"), withDestinationURL: base.appending(path: "outside"))
        try await body(base, try LocalWorkspace(root: root))
    }

    @Test func findsNestedAndDuplicateFilesWithoutIgnoredOnes() async throws {
        try await project { _, workspace in
            let files = await QuickOpenFile.collect(in: workspace)
            #expect(Set(files.map(\.path)) == [".gitignore", "a/", "a/b/", "a/b/c/", "a/b/c/Deep.swift",
                                               "x/", "x/Same.swift", "y/", "y/Same.swift"])
            let deep = try #require(await QuickOpenFile.lookup("deep", files: files, in: workspace))
            #expect(deep.files.map(\.path) == ["a/b/c/Deep.swift"])
            let same = try #require(await QuickOpenFile.lookup("same.swift", files: files, in: workspace))
            #expect(same.files.map(\.path) == ["x/Same.swift", "y/Same.swift"])
            let exact = try #require(await QuickOpenFile.lookup("y/Same.swift", files: files, in: workspace))
            #expect(exact.files.first?.path == "y/Same.swift" && exact.files.count == 1)
        }
    }

    @Test func exactPathsStayInTheProject() async throws {
        try await project { base, workspace in
            #expect(QuickOpenFile.exact("a/b/c", in: workspace)?.path == "a/b/c/")
            #expect(QuickOpenFile.exact("Project/x/Same.swift", in: workspace)?.path == "x/Same.swift")
            #expect(QuickOpenFile.exact(workspace.root.path + "/x/Same.swift", in: workspace)?.path == "x/Same.swift")
            #expect(QuickOpenFile.exact("out/Ignored.swift", in: workspace)?.path == "out/Ignored.swift")
            #expect(QuickOpenFile.exact(base.path + "/outside/Secret.swift", in: workspace) == nil)
            #expect(QuickOpenFile.exact("../outside/Secret.swift", in: workspace) == nil)
            #expect(QuickOpenFile.exact("link/Secret.swift", in: workspace) == nil)
        }
    }

    @Test func exactPathsUseTheCaseOnDisk() async throws {
        try await project { base, workspace in
            // Nothing to correct on a case-sensitive volume.
            guard FileManager.default.fileExists(atPath: workspace.root.path + "/X/same.swift") else { return }
            let files = await QuickOpenFile.collect(in: workspace)
            let found = try #require(await QuickOpenFile.lookup("X/same.swift", files: files, in: workspace))
            #expect(found.files.map(\.path) == ["x/Same.swift"])
            for text in ["X/same.swift", workspace.root.path + "/X/same.swift"] {
                let exact = try #require(QuickOpenFile.exact(text, roots: [workspace.root]))
                #expect(exact.path == "x/Same.swift")
                #expect(exact.url.path == workspace.root.path + "/x/Same.swift")
            }
            #expect(QuickOpenFile.exact("A/B", roots: [workspace.root], folders: true)?.path == "a/b/")
            // A link keeps its own name rather than its destination's.
            #expect(QuickOpenFile.exact("LINK/secret.swift", roots: [workspace.root])?.path == "link/Secret.swift")
        }
    }

    @Test func cancelledLookupGivesNothing() async throws {
        try await project { _, workspace in
            let files = await QuickOpenFile.collect(in: workspace)
            let task = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                let listed = await QuickOpenFile.collect(in: workspace)
                let found = await QuickOpenFile.lookup("deep", files: files, in: workspace)
                return listed.isEmpty && found == nil
            }
            #expect(await task.value)
        }
    }
}
