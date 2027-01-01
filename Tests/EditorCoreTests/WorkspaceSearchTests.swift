import EditorCore
import Foundation
import Testing

@Suite("Workspace search (Step 12)")
struct WorkspaceSearchTests {
    private func makeTempDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "pre-search-\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return FileNode.canonical(dir)
    }

    private func write(_ content: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
    }

    private func collect(
        query: SearchQuery,
        roots: [SearchRoot],
        openFileOverrides: [URL: String] = [:],
        gitExecutable: String? = "/usr/bin/git"
    ) async -> (files: [SearchFileResult], summary: SearchSummary?, error: SearchError?) {
        var files: [SearchFileResult] = []
        var summary: SearchSummary?
        var failure: SearchError?
        for await event in WorkspaceSearchEngine.search(
            query: query,
            roots: roots,
            openFileOverrides: openFileOverrides,
            gitExecutable: gitExecutable
        ) {
            switch event {
            case .fileMatched(let file): files.append(file)
            case .finished(let s): summary = s
            case .failed(let e): failure = e
            case .progress: break
            }
        }
        files.sort { $0.relativePath < $1.relativePath }
        return (files, summary, failure)
    }

    @Test func refreshKeepsPositionWhenSelectedMatchIsFixed() async throws {
        let root = try makeTempDir("refresh")
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appending(path: "a.txt")
        let b = root.appending(path: "b.txt")
        try write("foo", to: a)
        try write(Array(repeating: "foo", count: 8).joined(separator: "\n"), to: b)
        let query = SearchQuery(pattern: "foo")
        let roots = [SearchRoot(url: root)]
        let old = await collect(query: query, roots: roots, gitExecutable: nil).files
        let file = try #require(old.last)
        let selected = SearchTarget(file: file, match: try #require(file.matches.first { $0.line == 7 }))
        let unchanged = SearchTarget.refreshed(old.reversed(), replacing: old, selected: selected.id)
        #expect(unchanged.files == old)
        #expect(unchanged.selection == selected.id)

        try write("foo\nfoo\nfoo\nfoo\nfoo\nfoo\nfixed\nfoo", to: b)
        let new = await collect(query: query, roots: roots, gitExecutable: nil).files
        let refreshed = SearchTarget.refreshed(new.reversed(), replacing: old, selected: selected.id, collapsed: [a])
        let next = SearchTarget.adjacent(in: refreshed.files, collapsed: [a], current: refreshed.selection, backwards: false)
        #expect(next?.match.line == 8)
    }

    @Test func offlineNavigationAndMissingRoot() async throws {
        let root = try makeTempDir("offline")
        defer { try? FileManager.default.removeItem(at: root) }
        try write("a\nneedle", to: root.appending(path: "note.txt"))
        let roots = [SearchRoot(url: root), SearchRoot(url: root.appending(path: "missing"))]
        let result = await collect(query: SearchQuery(pattern: "needle"), roots: roots, gitExecutable: nil)
        #expect(result.summary?.statusLabel == "1 match in 1 file · 1 unavailable")
        let first = try #require(SearchTarget.adjacent(in: result.files, current: nil, backwards: false))
        #expect(first.match.line == 2)
        #expect(SearchTarget.adjacent(in: result.files, current: first.id, backwards: true)?.id == first.id)
        #expect(SearchTarget.adjacent(in: result.files, collapsed: [first.file.fileURL],
                                      current: nil, backwards: false) == nil)
    }

    @Test("Literal, case sensitivity, whole word, and regex matching options")
    func matchingOptions() throws {
        let text = """
        let token = 1
        let Token = 2
        let tokenizer = 3
        let my_token = 4
        // (token) + token-end
        """

        // Case-insensitive literal
        let m1 = try WorkspaceSearchEngine.CompiledMatcher(query: SearchQuery(pattern: "token"))
        let r1 = WorkspaceSearchEngine.searchText(text, matcher: m1)
        #expect(r1.matches.count == 6)
        #expect(r1.matches.map(\.line) == [1, 2, 3, 4, 5, 5])

        // Case-sensitive literal
        let m2 = try WorkspaceSearchEngine.CompiledMatcher(query: SearchQuery(pattern: "Token", isCaseSensitive: true))
        let r2 = WorkspaceSearchEngine.searchText(text, matcher: m2)
        #expect(r2.matches.count == 1)
        #expect(r2.matches[0].line == 2)
        #expect(r2.matches[0].column == 5)
        #expect(r2.matches[0].utf16Length == 5)

        // Whole-word case-insensitive (excludes `tokenizer` and `my_token`)
        let m3 = try WorkspaceSearchEngine.CompiledMatcher(query: SearchQuery(pattern: "token", isWholeWord: true))
        let r3 = WorkspaceSearchEngine.searchText(text, matcher: m3)
        #expect(r3.matches.map(\.line) == [1, 2, 5, 5])

        // Regex with anchors and case sensitivity
        let m4 = try WorkspaceSearchEngine.CompiledMatcher(
            query: SearchQuery(pattern: "^let\\s+[A-Z]\\w+", isRegex: true, isCaseSensitive: true)
        )
        let r4 = WorkspaceSearchEngine.searchText(text, matcher: m4)
        #expect(r4.matches.count == 1)
        #expect(r4.matches[0].line == 2)
        #expect(r4.matches[0].column == 1)

        // Invalid regex throws structured error
        #expect(throws: SearchError.self) {
            _ = try WorkspaceSearchEngine.CompiledMatcher(query: SearchQuery(pattern: "[unterminated", isRegex: true))
        }
    }

    @Test("Invalid regex streams a failed event")
    func invalidRegexStream() async throws {
        let dir = try makeTempDir("bad-regex")
        defer { try? FileManager.default.removeItem(at: dir) }
        try write("hello", to: dir.appending(path: "a.txt"))
        let res = await collect(
            query: SearchQuery(pattern: "(abc", isRegex: true),
            roots: [SearchRoot(url: dir, isMainFolder: true)]
        )
        #expect(res.files.isEmpty)
        #expect(res.summary == nil)
        if case .invalidRegex? = res.error {
            // Expected
        } else {
            Issue.record("Expected invalidRegex error, got \(String(describing: res.error))")
        }
    }

    @Test("Glob parsing and include/exclude glob filtering")
    func globFiltering() async throws {
        #expect(SearchQuery.parseGlobs("*.swift, Sources/**/*.{ts,tsx}; !ignored") == ["*.swift", "Sources/**/*.{ts,tsx}", "!ignored"])

        let swiftGlob = try #require(GlobMatcher(pattern: "*.swift"))
        #expect(swiftGlob.matches("App.swift"))
        #expect(swiftGlob.matches("Sources/Pre/App.swift"))
        #expect(!swiftGlob.matches("Sources/Pre/App.swift.bak"))

        let braceGlob = try #require(GlobMatcher(pattern: "Sources/**/*.{swift,md}"))
        #expect(braceGlob.matches("Sources/A.swift"))
        #expect(braceGlob.matches("Sources/Sub/ReadMe.md"))
        #expect(!braceGlob.matches("Tests/A.swift"))

        let dir = try makeTempDir("globs")
        defer { try? FileManager.default.removeItem(at: dir) }
        try write("needle here\n", to: dir.appending(path: "Sources/App.swift"))
        try write("needle here\n", to: dir.appending(path: "Sources/Notes.md"))
        try write("needle here\n", to: dir.appending(path: "Tests/AppTests.swift"))
        try write("needle here\n", to: dir.appending(path: "build/out.swift"))

        let res = await collect(
            query: SearchQuery(
                pattern: "needle",
                includeGlobs: ["*.swift", "Sources/*.md"],
                excludeGlobs: ["Tests/**", "build/"]
            ),
            roots: [SearchRoot(url: dir, isMainFolder: true)],
            gitExecutable: nil
        )
        #expect(res.files.map(\.relativePath) == ["Sources/App.swift", "Sources/Notes.md"])
    }

    @Test("Honors .gitignore in a real Git repo and always excludes .git and .pre")
    func gitRepoIgnoreRules() async throws {
        let dir = try makeTempDir("git-repo")
        defer { try? FileManager.default.removeItem(at: dir) }

        let initResult = await ProcessRunner.shared.run(ProcessRequest(
            executable: "/usr/bin/git",
            arguments: ["init", "-q"],
            workingDirectory: dir
        ))
        #expect(initResult.outcome.isSuccess)

        try write("*.log\nignored_dir/\n", to: dir.appending(path: ".gitignore"))
        try write("magic_token tracked\n", to: dir.appending(path: "tracked.swift"))
        try write("magic_token untracked\n", to: dir.appending(path: "untracked.swift"))
        try write("magic_token ignored log\n", to: dir.appending(path: "debug.log"))
        try write("magic_token ignored dir\n", to: dir.appending(path: "ignored_dir/secret.swift"))
        try write("magic_token inside pre\n", to: dir.appending(path: ".pre/settings.json"))

        let addResult = await ProcessRunner.shared.run(ProcessRequest(
            executable: "/usr/bin/git",
            arguments: ["add", ".gitignore", "tracked.swift"],
            workingDirectory: dir
        ))
        #expect(addResult.outcome.isSuccess)

        let respected = await collect(
            query: SearchQuery(pattern: "magic_token", respectGitignore: true),
            roots: [SearchRoot(url: dir, isMainFolder: true)]
        )
        #expect(respected.files.map(\.relativePath) == ["tracked.swift", "untracked.swift"])

        let unrespected = await collect(
            query: SearchQuery(pattern: "magic_token", respectGitignore: false),
            roots: [SearchRoot(url: dir, isMainFolder: true)]
        )
        // Still excludes .git and .pre even when respectGitignore is false.
        #expect(unrespected.files.map(\.relativePath) == ["debug.log", "ignored_dir/secret.swift", "tracked.swift", "untracked.swift"])
    }

    @Test("Changed Files Only works when the workspace is a subfolder of the repo")
    func changedFilesInRepoSubfolder() async throws {
        let repo = try makeTempDir("git-sub")
        defer { try? FileManager.default.removeItem(at: repo) }
        func git(_ args: [String]) async {
            _ = await ProcessRunner.shared.run(ProcessRequest(executable: "/usr/bin/git", arguments: args, workingDirectory: repo))
        }
        await git(["init", "-q"])
        try write("needle a\n", to: repo.appending(path: "app/a.swift"))
        try write("needle b\n", to: repo.appending(path: "app/b.swift"))
        try write("needle c\n", to: repo.appending(path: "other/c.swift"))
        await git(["add", "."])
        await git(["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "init"])
        try write("needle a changed\n", to: repo.appending(path: "app/a.swift"))
        try write("needle c changed\n", to: repo.appending(path: "other/c.swift"))

        let res = await collect(
            query: SearchQuery(pattern: "needle", changedFilesOnly: true),
            roots: [SearchRoot(url: repo.appending(path: "app", directoryHint: .isDirectory), isMainFolder: true)]
        )
        #expect(res.files.map(\.relativePath) == ["a.swift"])
    }

    @Test("Changed Files Only skips a non-Git root instead of returning all its files")
    func changedFilesSkipsNonGitRoot() async throws {
        let dir = try makeTempDir("plain")
        defer { try? FileManager.default.removeItem(at: dir) }
        try write("needle\n", to: dir.appending(path: "a.swift"))

        let res = await collect(
            query: SearchQuery(pattern: "needle", changedFilesOnly: true),
            roots: [SearchRoot(url: dir, isMainFolder: true)]
        )
        #expect(res.files.isEmpty)
    }

    @Test("Changed Files Only uses given paths where there is no git to run")
    func changedFilesFromGivenPaths() async throws {
        let dir = try makeTempDir("given")
        defer { try? FileManager.default.removeItem(at: dir) }
        try write("needle\n", to: dir.appending(path: "a.swift"))
        try write("needle\n", to: dir.appending(path: "new/b.swift"))

        func paths(_ changedFilesOnly: Bool) async -> [String] {
            var found: [String] = []
            for await event in WorkspaceSearchEngine.search(
                query: SearchQuery(pattern: "needle", changedFilesOnly: changedFilesOnly),
                roots: [SearchRoot(url: dir, isMainFolder: true)], gitExecutable: nil, changedPaths: ["new/b.swift"]
            ) {
                if case .fileMatched(let file) = event { found.append(file.relativePath) }
            }
            return found.sorted()
        }
        #expect(await paths(true) == ["new/b.swift"])
        #expect(await paths(false) == ["a.swift", "new/b.swift"])
    }

    @Test("Filtered walk in non-Git folder honors .gitignore and negation")
    func nonGitFilteredWalk() async throws {
        let dir = try makeTempDir("non-git")
        defer { try? FileManager.default.removeItem(at: dir) }

        try write("*.tmp\n!keep.tmp\ndist/\n", to: dir.appending(path: ".gitignore"))
        try write("hello world\n", to: dir.appending(path: "main.swift"))
        try write("hello world\n", to: dir.appending(path: "drop.tmp"))
        try write("hello world\n", to: dir.appending(path: "keep.tmp"))
        try write("hello world\n", to: dir.appending(path: "dist/bundle.js"))
        try write("hello world\n", to: dir.appending(path: ".pre/main-area.json"))

        let res = await collect(
            query: SearchQuery(pattern: "hello", respectGitignore: true),
            roots: [SearchRoot(url: dir, isMainFolder: true)],
            gitExecutable: nil
        )
        #expect(res.files.map(\.relativePath) == ["keep.tmp", "main.swift"])
    }

    @Test("Skips binary files and very large files, and decodes Step 3 encodings")
    func binaryLargeAndEncodings() async throws {
        let dir = try makeTempDir("encodings")
        defer { try? FileManager.default.removeItem(at: dir) }

        // UTF-8 with BOM + CRLF
        let utf8BOM = try TextFile.encode("first\r\nfind_me utf8bom\r\nlast", format: TextFormat(encoding: .utf8, hasByteOrderMark: true, lineEnding: .crlf))
        try utf8BOM.write(to: dir.appending(path: "utf8bom.txt"))

        // UTF-16 LE with BOM
        let utf16LE = try TextFile.encode("header\nfind_me utf16le\n", format: TextFormat(encoding: .utf16LittleEndian, hasByteOrderMark: true, lineEnding: .lf))
        try utf16LE.write(to: dir.appending(path: "utf16le.txt"))

        // UTF-16 BE without BOM
        let utf16BE = try TextFile.encode("line1\nfind_me utf16be\nline3", format: TextFormat(encoding: .utf16BigEndian, hasByteOrderMark: false, lineEnding: .lf))
        try utf16BE.write(to: dir.appending(path: "utf16be.txt"))

        // UTF-32 LE with BOM
        let utf32LE = try TextFile.encode("find_me utf32le", format: TextFormat(encoding: .utf32LittleEndian, hasByteOrderMark: true, lineEnding: .lf))
        try utf32LE.write(to: dir.appending(path: "utf32le.txt"))

        // Binary file containing the ASCII needle alongside NUL bytes and invalid UTF-8
        var binaryBytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0xFF, 0xFE]
        binaryBytes.append(contentsOf: "find_me inside binary".utf8)
        binaryBytes.append(contentsOf: [0x00, 0x00, 0x01, 0x02, 0xFF])
        try Data(binaryBytes).write(to: dir.appending(path: "image.png"))

        // Large file exceeding custom maxFileSizeBytes
        let large = String(repeating: "padding line\n", count: 200) + "find_me large\n"
        try Data(large.utf8).write(to: dir.appending(path: "huge.txt"))

        let res = await collect(
            query: SearchQuery(pattern: "find_me", maxFileSizeBytes: 512),
            roots: [SearchRoot(url: dir, isMainFolder: true)],
            gitExecutable: nil
        )
        #expect(res.files.map(\.relativePath) == ["utf16be.txt", "utf16le.txt", "utf32le.txt", "utf8bom.txt"])
        #expect(res.files.first(where: { $0.relativePath == "utf8bom.txt" })?.matches.first?.line == 2)
        #expect(res.files.first(where: { $0.relativePath == "utf16le.txt" })?.matches.first?.line == 2)
        #expect(res.files.first(where: { $0.relativePath == "utf16be.txt" })?.matches.first?.line == 2)
        #expect(res.files.first(where: { $0.relativePath == "utf32le.txt" })?.matches.first?.line == 1)
        #expect(res.summary?.skippedBinaryFiles == 1)
        #expect(res.summary?.skippedLargeFiles == 1)
    }

    @Test("Searches main and reference folders plus unsaved open buffer overrides")
    func multiRootAndBufferOverrides() async throws {
        let mainDir = try makeTempDir("main")
        let refDir = try makeTempDir("ref")
        defer {
            try? FileManager.default.removeItem(at: mainDir)
            try? FileManager.default.removeItem(at: refDir)
        }

        let mainFile = mainDir.appending(path: "Main.swift")
        let refFile = refDir.appending(path: "Helper.swift")
        try write("let oldText = 1\n", to: mainFile)
        try write("let sharedNeedle = 2\n", to: refFile)

        let res = await collect(
            query: SearchQuery(pattern: "sharedNeedle"),
            roots: [
                SearchRoot(url: mainDir, label: "MainProj", isMainFolder: true),
                SearchRoot(url: refDir, label: "RefLib", isMainFolder: false)
            ],
            openFileOverrides: [mainFile: "let sharedNeedle = 99 // unsaved\n"],
            gitExecutable: nil
        )
        #expect(res.files.count == 2)
        #expect(res.files.contains(where: { $0.rootLabel == "MainProj" && $0.relativePath == "Main.swift" }))
        #expect(res.files.contains(where: { $0.rootLabel == "RefLib" && $0.relativePath == "Helper.swift" }))
    }

    @Test("Long lines window preview around match with valid UTF-16 highlight range")
    func longLinePreviewWindow() throws {
        let prefix = String(repeating: "a", count: 150)
        let suffix = String(repeating: "b", count: 150)
        let line = "    \(prefix)TARGET\(suffix)"
        let matcher = try WorkspaceSearchEngine.CompiledMatcher(query: SearchQuery(pattern: "TARGET"))
        let res = WorkspaceSearchEngine.searchText(line, matcher: matcher)
        let match = try #require(res.matches.first)
        #expect(match.column == 155)
        #expect(match.utf16Length == 6)
        #expect(match.previewText.hasPrefix("…"))
        #expect(match.previewText.hasSuffix("…"))
        let nsPreview = match.previewText as NSString
        let extracted = nsPreview.substring(with: NSRange(location: match.previewMatchStart, length: match.previewMatchLength))
        #expect(extracted == "TARGET")
    }

    @Test("Stream cancellation terminates promptly")
    func streamCancellation() async throws {
        let dir = try makeTempDir("cancel")
        defer { try? FileManager.default.removeItem(at: dir) }
        for i in 0..<40 {
            try write("line \(i) needle\n", to: dir.appending(path: "file\(i).txt"))
        }

        let task = Task {
            var count = 0
            for await event in WorkspaceSearchEngine.search(
                query: SearchQuery(pattern: "needle"),
                roots: [SearchRoot(url: dir, isMainFolder: true)],
                gitExecutable: nil
            ) {
                if case .fileMatched = event {
                    count += 1
                    if count == 1 { break }
                }
            }
            return count
        }
        let received = await task.value
        #expect(received == 1)
    }

    @Test("Search plan ranks code before tests before docs, and non-comment hits above comment-only hits")
    func searchPlanDeterministicRanking() async throws {
        let dir = try makeTempDir("plan-ranking")
        defer { try? FileManager.default.removeItem(at: dir) }

        let files: [(String, String)] = [
            ("README.md", "parseTasksJSON parses tasks.json.\nparseTasksJSON again.\n"),
            ("Tests/TasksTests.swift", "func testParseTasksJSON() { parseTasksJSON() }\n"),
            ("Sources/CommentOnly.swift", "// See parseTasksJSON for tasks.json handling\n"),
            ("Sources/Tasks.swift", "let parser = parseTasksJSON()\n")
        ]
        for (rel, body) in files {
            let url = dir.appending(path: rel)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try body.write(to: url, atomically: true, encoding: .utf8)
        }

        let plan = SearchPlan(
            clauses: [SearchPlanClause(tool: .text, query: "parseTasksJSON")],
            contentScope: .all
        )
        let root = SearchRoot(url: dir, label: "ws", isMainFolder: true)
        var results: [SearchFileResult] = []
        for await event in WorkspaceSearchEngine.searchPlan(plan: plan, roots: [root], gitExecutable: nil) {
            if case .fileMatched(let file) = event { results.append(file) }
        }

        #expect(results.map(\.relativePath) == [
            "Sources/Tasks.swift",
            "Sources/CommentOnly.swift",
            "Tests/TasksTests.swift",
            "README.md"
        ])
    }

    @Test("Find smart entry and CommandRegistry shortcut registration")
    func smartEntryAndCommandRegistration() {
        let registry = CommandRegistry()
        #expect(registry.shortcuts[.findInFiles] == "cmd+shift+f")
        #expect(EditorCommand.findInFiles.descriptor.title == "Find in Files…")
        #expect(EditorCommand.findInFiles.arguments == ["query"])

        var folders = WindowFolders(main: URL(filePath: "/tmp/workspace"))
        #expect(!folders.entries.contains(where: { $0.id == SmartEntry.findID }))
        folders.isFindShown = true
        #expect(folders.entries.contains(where: { $0.id == SmartEntry.findID && $0.kind == .find && !$0.isPersistent }))
    }

    @Test func contentScopeAndSymbolDeclarationFiltering() async throws {
        let dir = try makeTempDir("scope-symbols")
        defer { try? FileManager.default.removeItem(at: dir) }

        let codeURL = dir.appending(path: "Sources/Parser.swift")
        let testURL = dir.appending(path: "Tests/ParserTests.swift")
        let docURL = dir.appending(path: "docs/Parser.md")
        try FileManager.default.createDirectory(at: codeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: testURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: docURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        try """
        // parseTasks helper comment
        public struct TasksParser {
            func parseTasks() -> Int {
                return runParseTasks()
            }
        }
        """.write(to: codeURL, atomically: true, encoding: .utf8)
        try """
        func testParseTasks() {
            let p = TasksParser()
            _ = p.parseTasks()
        }
        """.write(to: testURL, atomically: true, encoding: .utf8)
        try "# parseTasks documentation\n".write(to: docURL, atomically: true, encoding: .utf8)

        let root = SearchRoot(url: dir, label: "ws", isMainFolder: true)

        // Code-only + symbols-only should match only the declaration line in Sources/Parser.swift.
        let query = SearchQuery(pattern: "parseTasks", symbolsOnly: true, contentScope: .code)
        var results: [SearchFileResult] = []
        for await event in WorkspaceSearchEngine.search(query: query, roots: [root], gitExecutable: nil) {
            if case .fileMatched(let file) = event { results.append(file) }
        }
        #expect(results.count == 1)
        #expect(results[0].relativePath == "Sources/Parser.swift")
        #expect(results[0].matches.map(\.line) == [3])

        // Docs-only scope matches only docs/Parser.md.
        var docResults: [SearchFileResult] = []
        for await event in WorkspaceSearchEngine.search(query: SearchQuery(pattern: "parseTasks", contentScope: .docs), roots: [root], gitExecutable: nil) {
            if case .fileMatched(let file) = event { docResults.append(file) }
        }
        #expect(docResults.map(\.relativePath) == ["docs/Parser.md"])
    }

    @Test func multiClauseSearchPlanFanOutDeduplicationAndRanking() async throws {
        let dir = try makeTempDir("multi-clause-plan")
        defer { try? FileManager.default.removeItem(at: dir) }

        let primaryURL = dir.appending(path: "Sources/SidebarSwipeHandler.swift")
        let secondaryURL = dir.appending(path: "Sources/Notes.swift")
        try FileManager.default.createDirectory(at: primaryURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        try """
        public struct SidebarSwipeHandler {
            func handleSwipeClose(in sidebar: String) {
                print("closing sidebar on swipe")
            }
        }
        """.write(to: primaryURL, atomically: true, encoding: .utf8)
        try """
        // mentions swipe once without sidebar or close
        let swipeCount = 1
        """.write(to: secondaryURL, atomically: true, encoding: .utf8)

        let plan = SearchPlan(
            clauses: [
                SearchPlanClause(tool: .symbol, query: "handleSwipeClose"),
                SearchPlanClause(tool: .coOccurring, query: "swipe close sidebar"),
                SearchPlanClause(tool: .path, query: "Sidebar Swipe"),
                SearchPlanClause(tool: .text, query: "swipe")
            ],
            contentScope: .code
        )
        let root = SearchRoot(url: dir, label: "ws", isMainFolder: true)
        var results: [SearchFileResult] = []
        for await event in WorkspaceSearchEngine.searchPlan(plan: plan, roots: [root], gitExecutable: nil) {
            if case .fileMatched(let file) = event { results.append(file) }
        }

        // Primary file matches all 4 clauses + symbol + path, so it must rank first.
        #expect(results.count == 2)
        #expect(results[0].relativePath == "Sources/SidebarSwipeHandler.swift")
        // Deduplication: line 2 shouldn't have duplicate (line, column) entries from overlapping clauses.
        let lineCols = results[0].matches.map { "\($0.line):\($0.column)" }
        #expect(Set(lineCols).count == lineCols.count)
    }

    @Test func readBoundedLinesRespectsLineAndCharacterLimits() throws {
        let dir = try makeTempDir("bounded-lines")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appending(path: "Long.swift")
        let content = (1...100).map { "let line\($0) = \"\(String(repeating: "x", count: 40))\"" }.joined(separator: "\n")
        try content.write(to: fileURL, atomically: true, encoding: .utf8)

        let slice = WorkspaceSearchEngine.readBoundedLines(fileURL: fileURL, startLine: 10, maxLines: 20, maxCharacters: 300)
        #expect(!slice.isEmpty)
        #expect(slice.count <= 20)
        #expect(slice.first?.hasPrefix("L10:") == true)
        let totalChars = slice.reduce(0) { $0 + $1.count + 1 }
        #expect(totalChars <= 360)
    }
}

@Test func searchGroundingWordsAndDeclaredNames() async throws {
    #expect(SearchGrounding.identifierWords("ClaudeEventParser.swift") == ["Claude", "Event", "Parser", "swift"])
    #expect(SearchGrounding.identifierWords("JSONDecoder afm3") == ["JSON", "Decoder", "afm", "3"])
    #expect(SearchGrounding.stem("parsing") == SearchGrounding.stem("parser"))
    #expect(SearchGrounding.terms(in: "where do we parse tasks.json").map(\.word) == ["parse", "tasks", "json"])

    #expect(SearchGrounding.declaredName(in: "public struct TaskDefinition: Codable {") == "TaskDefinition")
    #expect(SearchGrounding.declaredName(in: "    @MainActor func refineActiveSearch(in window: W) {") == "refineActiveSearch")
    #expect(SearchGrounding.declaredName(in: "    static let maxFiles = 4") == "maxFiles")
    #expect(SearchGrounding.declaredName(in: "        let trimmed = text") == nil)  // local variable
    #expect(SearchGrounding.declaredName(in: "        case .fileMatched(let file):") == nil)

    let dir = FileManager.default.temporaryDirectory.appending(path: "pre-ground-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir.appending(path: "Sources"), withIntermediateDirectories: true)
    try Data("struct TaskDefinition {}\nfunc loadTasksFile() {}\n".utf8).write(to: dir.appending(path: "Sources/Tasks.swift"))
    try Data("struct SidebarRow {}\n".utf8).write(to: dir.appending(path: "Sources/Sidebar.swift"))
    try Data([0x00, 0x01]).write(to: dir.appending(path: "Sources/font.woff2"))

    let roots = [SearchRoot(url: FileNode.canonical(dir), isMainFolder: true)]
    let vocabulary = await WorkspaceNameIndex().vocabulary(for: "where do we load tasks", roots: roots, gitExecutable: nil)
    #expect(vocabulary.paths == ["Sources/Tasks.swift"])
    #expect(vocabulary.symbols.map(\.name).contains("loadTasksFile"))
    #expect(!vocabulary.symbols.map(\.name).contains("SidebarRow"))
}

@Test func groundingSkipsFilesDeletedButStillInGitIndex() async throws {
    let repo = FileNode.canonical(FileManager.default.temporaryDirectory.appending(path: "pre-ground-del-\(UUID().uuidString)", directoryHint: .isDirectory))
    defer { try? FileManager.default.removeItem(at: repo) }
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    func git(_ args: [String]) async {
        _ = await ProcessRunner.shared.run(ProcessRequest(executable: "/usr/bin/git", arguments: args, workingDirectory: repo))
    }
    await git(["init", "-q"])
    try Data("struct TaskParser {}\n".utf8).write(to: repo.appending(path: "TaskParser.swift"))
    try Data("struct TaskRunner {}\n".utf8).write(to: repo.appending(path: "TaskRunner.swift"))
    await git(["add", "."])
    try FileManager.default.removeItem(at: repo.appending(path: "TaskParser.swift"))

    let ranked = await WorkspaceNameIndex().rankedFiles(for: "task parser", roots: [SearchRoot(url: repo, isMainFolder: true)])
    #expect(ranked.map(\.relativePath) == ["TaskRunner.swift"])
}

@Test func typoCorrectionDistanceAndGrounding() async throws {
    #expect(TypoCorrection.distance("parser", "parsr", limit: 2) == 1)
    #expect(TypoCorrection.distance("Definition", "definitoin", limit: 2) == 1)  // swapped neighbours
    #expect(TypoCorrection.distance("sidebar", "toolbar", limit: 1) == 2)        // stops past the limit
    #expect(TypoCorrection.closest(to: "tsks", in: ["tasks": 1]).isEmpty)         // too short to correct
    #expect(TypoCorrection.closest(to: "prase", in: ["parse": 3, "phrase": 1, "parser": 5]) == ["parse", "phrase"])

    let dir = FileManager.default.temporaryDirectory.appending(path: "pre-typo-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir.appending(path: "Sources"), withIntermediateDirectories: true)
    try Data("struct TaskDefinition {}\nfunc parseTasksFile() {}\n".utf8).write(to: dir.appending(path: "Sources/Tasks.swift"))
    try Data("struct SidebarRow {}\n".utf8).write(to: dir.appending(path: "Sources/Sidebar.swift"))
    let roots = [SearchRoot(url: FileNode.canonical(dir), isMainFolder: true)]
    let index = WorkspaceNameIndex()

    let vocabulary = await index.vocabulary(for: "where is the sidebr row", roots: roots, gitExecutable: nil)
    #expect(vocabulary.corrections == [SearchVocabulary.Correction(typed: "sidebr", suggestions: ["sidebar"])])
    #expect(vocabulary.paths.first == "Sources/Sidebar.swift")
    #expect(vocabulary.promptLines.first?.contains("sidebr → sidebar") == true)

    #expect(await index.spellingSuggestion(for: "TaskDefinitoin", roots: roots, gitExecutable: nil) == "TaskDefinition")
    #expect(await index.spellingSuggestion(for: "parse tsaks", roots: roots, gitExecutable: nil) == "parse tasks")
    #expect(await index.spellingSuggestion(for: "SidebarRow", roots: roots, gitExecutable: nil) == nil)
    #expect(await index.spellingSuggestion(for: "taskdefinitoin", roots: roots, gitExecutable: nil) == "taskdefinition")
    #expect(await index.spellingSuggestion(for: "taskdefinitoin", caseSensitive: true, roots: roots, gitExecutable: nil) == "TaskDefinition")
}
