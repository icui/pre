import EditorCore
import Foundation
import Testing

struct PreFolderTests {
    private func gitignore(_ main: URL) -> String? {
        try? String(contentsOf: main.appending(path: ".pre/.gitignore"), encoding: .utf8)
    }

    @Test func creatingDotPreKeepsItOutOfGitByDefault() throws {
        let main = try TemporaryFolder()
        try PreFolder.prepare(main: main.url)
        #expect(gitignore(main.url) == PreFolder.gitignoreContents)
        // The user's own files are untouched.
        #expect(!FileManager.default.fileExists(atPath: main.url.appending(path: ".gitignore").path))
    }

    @Test func savingReferencesCreatesTheGitignoreToo() throws {
        let root = try TemporaryFolder()
        let lib = root.url.appending(path: "lib")
        try FileManager.default.createDirectory(at: lib, withIntermediateDirectories: true)
        try ReferenceStore.save([lib], main: root.url)
        #expect(gitignore(root.url) == PreFolder.gitignoreContents)
    }

    @Test func turningTheSettingOffRemovesOnlyPresOwnGitignore() throws {
        let main = try TemporaryFolder()
        try PreFolder.prepare(main: main.url)
        try PreFolder.applyGitSetting(main: main.url, keepOutOfGit: false)
        #expect(gitignore(main.url) == nil)
        // Back on, it returns; a hand-edited one survives being turned off.
        try PreFolder.prepare(main: main.url, keepOutOfGit: true)
        try Data("*\n!tasks.json\n".utf8).write(to: main.url.appending(path: ".pre/.gitignore"))
        try PreFolder.applyGitSetting(main: main.url, keepOutOfGit: false)
        #expect(gitignore(main.url) == "*\n!tasks.json\n")
    }

    @Test func withTheSettingOffNoGitignoreIsWritten() throws {
        let main = try TemporaryFolder()
        try PreFolder.prepare(main: main.url, keepOutOfGit: false)
        #expect(FileManager.default.fileExists(atPath: main.url.appending(path: ".pre").path))
        #expect(gitignore(main.url) == nil)
    }

    @Test func gitReallyIgnoresDotPre() throws {
        let main = try TemporaryFolder()
        func git(_ args: String...) throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", main.url.path] + args
            let pipe = Pipe()
            process.standardOutput = pipe
            try process.run()
            process.waitUntilExit()
            return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        }
        _ = try git("init", "-q")
        try Data().write(to: main.url.appending(path: "a.swift"))
        try PreFolder.prepare(main: main.url)
        try Data("{}".utf8).write(to: main.url.appending(path: ".pre/references.json"))
        #expect(try git("status", "--porcelain", "--untracked-files=all") == "?? a.swift\n")
    }
}
