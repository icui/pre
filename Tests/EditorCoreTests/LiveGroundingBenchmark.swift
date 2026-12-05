import EditorCore
import Foundation
import Testing

/// Opt-in live measurement of search grounding on this repository (`PRE_LIVE_AFM3=1`).
/// Uses only the on-device model. Prints `[GROUND]` lines; asserts nothing about quality.
@Suite("Live search grounding benchmark")
struct LiveGroundingBenchmark {
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Question → file names (without extension) that answer it.
    static let cases: [(question: String, expected: [String])] = [
        ("where do we parse tasks.json", ["Tasks"]),
        ("find sidebar swipe close handling", ["SidebarClose", "SidebarCloseUI", "SwipeTracker", "SwipeController"]),
        ("how is the claude stream json decoded", ["ClaudeEventParser", "AgentStreamParser"]),
        ("where are unsaved changes confirmed before quitting", ["UnsavedChanges", "UnsavedChangesUI"]),
        ("how do we discard a git hunk", ["GitHunkPatch", "GitDiscard"]),
        ("where is the login shell PATH loaded", ["ShellEnvironment", "AppEnvironmentStore"]),
        ("how are keyboard shortcuts customized", ["Keybindings", "KeyboardShortcutsSettings", "KeybindingDispatch"]),
        ("where do we detect files changed on disk", ["DiskChanges", "DiskSync"]),
        ("how does the agent ask for permission to run a command", ["AgentPermissions"]),
        ("how are rate limits shown for codex", ["AgentRateLimits", "AgentUsageUI"]),
        ("where is syntax coloring done", ["SyntaxHighlighter", "SyntaxScanner", "SyntaxTheme"]),
        ("kill a running build", ["TaskRuns", "TasksManager", "TasksUI"]),
        ("where do popups get positioned", ["PopupPlacement", "PopupLayer"]),
        ("how is the chat title generated", ["ChatSessions", "AFM3Intelligence", "InterfaceIntelligence"]),
        ("how do we remember recently opened folders", ["RecentFolders"]),
        ("where are file type icons picked", ["IconPack", "IconViews"]),
        ("how is the previous terminal command recalled", ["TerminalHistory"]),
        ("where is inline math typeset", ["ChatMath", "ChatMathRenderer"])
    ]

    static func rank(of expected: [String], in paths: [String]) -> Int? {
        paths.firstIndex { path in
            expected.contains(((path as NSString).lastPathComponent as NSString).deletingPathExtension)
        }.map { $0 + 1 }
    }

    static func runPlan(_ proposal: SearchQueryProposal?, roots: [SearchRoot]) async -> [String] {
        guard let proposal else { return [] }
        var paths: [String] = []
        for await event in WorkspaceSearchEngine.searchPlan(plan: proposal.searchPlan, roots: roots) {
            if case .fileMatched(let file) = event { paths.append(file.relativePath) }
        }
        return paths
    }

    static func fmt(_ rank: Int?) -> String { rank.map(String.init) ?? "-" }

    @Test(
        "Grounded search proposals versus ungrounded on this repo",
        .enabled(if: ProcessInfo.processInfo.environment["PRE_LIVE_AFM3"] == "1")
    )
    func groundedSearchBenchmark() async {
        let provider = AFM3InterfaceIntelligence(registry: .builtIn)
        guard provider.availability().isAvailable else {
            print("[GROUND] model unavailable")
            return
        }
        let roots = [SearchRoot(url: Self.repoRoot, isMainFolder: true)]
        let index = WorkspaceNameIndex()
        let t0 = ContinuousClock.now
        await index.prewarm(roots: roots)
        print("[GROUND] index prewarm \(t0.duration(to: .now))")

        let base = SearchProposalRequest(
            question: "",
            workspaceName: "pre",
            topLevelEntries: ["Sources/", "Tests/", "docs/", "scripts/", "Package.swift", "README.md"],
            commonExtensions: [".swift", ".md", ".json"]
        )
        let conditions = ["none", "grounded"]
        var hits1 = [0, 0], hits5 = [0, 0], found = [0, 0]
        var vocabHits = 0
        var vocabRR = 0.0
        var totalMs = [0.0, 0.0]
        var vocabMs = 0.0
        var misses: [(question: String, expected: [String], proposal: SearchQueryProposal?)] = []

        for (question, expected) in Self.cases {
            var line = "[GROUND] \(question)"
            for (ci, condition) in conditions.enumerated() {
                var vocabulary = SearchVocabulary.empty
                if ci > 0 {
                    let tv = ContinuousClock.now
                    vocabulary = await index.vocabulary(for: question, roots: roots)
                    let ms = Double(tv.duration(to: .now).components.attoseconds) / 1e15
                        + Double(tv.duration(to: .now).components.seconds) * 1000
                    vocabMs += ms
                    if let vr = Self.rank(of: expected, in: vocabulary.paths) {
                        vocabHits += 1
                        vocabRR += 1 / Double(vr)
                    }
                }
                let request = SearchProposalRequest(
                    question: question,
                    workspaceName: base.workspaceName,
                    topLevelEntries: base.topLevelEntries,
                    commonExtensions: base.commonExtensions,
                    vocabulary: vocabulary
                )
                let tp = ContinuousClock.now
                let proposal = await provider.proposeSearch(request)
                let d = tp.duration(to: .now)
                totalMs[ci] += Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
                let results = await Self.runPlan(proposal, roots: roots)
                let r = Self.rank(of: expected, in: results)
                if r == 1 { hits1[ci] += 1 }
                if let r, r <= 5 { hits5[ci] += 1 }
                if r != nil { found[ci] += 1 }
                if ci == 1, (r ?? 99) > 5 { misses.append((question, expected, proposal)) }
                let q = proposal?.proposedQuery
                let clauses = (proposal?.clauses.map(\.badgeLabel).joined(separator: " | ") ?? "nil")
                    + " scope=\(q?.contentScope.rawValue ?? "-") git=\(q?.gitScope.rawValue ?? "-") inc=\(q?.includeGlobs ?? []) exc=\(q?.excludeGlobs ?? [])"
                line += "\n[GROUND]   \(condition): rank=\(Self.fmt(r))/\(results.count) [\(clauses)]"
                if ci == 1 { line += "\n[GROUND]   vocab paths: \(vocabulary.paths.prefix(5).joined(separator: ", "))\n[GROUND]   vocab names: \(vocabulary.symbols.prefix(8).map(\.name).joined(separator: ", "))" }
            }
            print(line)
        }
        let n = Self.cases.count
        for (ci, condition) in conditions.enumerated() {
            print("[GROUND] SUMMARY \(condition): top1=\(hits1[ci])/\(n) top5=\(hits5[ci])/\(n) found=\(found[ci])/\(n) avgModelMs=\(Int(totalMs[ci] / Double(n)))")
        }
        print("[GROUND] SUMMARY vocabulary contains expected file: \(vocabHits)/\(n) MRR=\(String(format: "%.2f", vocabRR / Double(n))) avgVocabMs=\(Int(vocabMs / Double(n)))")

        // Refinement: first files in listing order (old behavior) versus files ranked for the question.
        let listed = await WorkspaceSearchEngine.listFiles(roots: roots).map(\.relativePath)
        var refineOld = 0, refineNew = 0
        for miss in misses {
            let previous = miss.proposal?.clauses ?? []
            let oldRequest = SearchRefinementRequest(question: miss.question, previousClauses: previous, samplePaths: Array(listed.prefix(50)))
            let ranked = await index.rankedFiles(for: miss.question, roots: roots).prefix(50).map(\.relativePath)
            let newRequest = SearchRefinementRequest(question: miss.question, previousClauses: previous, samplePaths: Array(ranked))
            let oldProposal = await provider.refineSearch(oldRequest)
            let newProposal = await provider.refineSearch(newRequest)
            let oldRank = Self.rank(of: miss.expected, in: await Self.runPlan(oldProposal, roots: roots))
            let newRank = Self.rank(of: miss.expected, in: await Self.runPlan(newProposal, roots: roots))
            print("[GROUND]   refine ranked clauses: \(newProposal?.clauses.map(\.badgeLabel).joined(separator: " | ") ?? "nil") scope=\(newProposal?.proposedQuery.contentScope.rawValue ?? "-")")
            if let r = oldRank, r <= 5 { refineOld += 1 }
            if let r = newRank, r <= 5 { refineNew += 1 }
            print("[GROUND] refine \(miss.question): listing-order rank=\(Self.fmt(oldRank)) ranked rank=\(Self.fmt(newRank))")
        }
        print("[GROUND] SUMMARY refine top5 on \(misses.count) misses: listing-order=\(refineOld) ranked=\(refineNew)")
    }

    /// The picker's original file ranking: draft words (3+ letters) found in the path, then by path.
    static func pathWordRanking(_ draft: String, files: [String]) -> [String] {
        let parts = draft.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let words: [String] = parts.map(String.init).filter { $0.count >= 3 }
        var scored: [(path: String, hits: Int)] = []
        for path in files {
            let lower = path.lowercased()
            var hits = 0
            for word in words where lower.contains(word) { hits += 1 }
            scored.append((path, hits))
        }
        scored.sort { lhs, rhs in lhs.hits != rhs.hits ? lhs.hits > rhs.hits : lhs.path < rhs.path }
        return scored.map(\.path)
    }

    @Test(
        "Chat context candidates: path-word ranking versus grounded ranking",
        .enabled(if: ProcessInfo.processInfo.environment["PRE_LIVE_AFM3"] == "1")
    )
    func groundedChatContextBenchmark() async {
        let provider = AFM3InterfaceIntelligence(registry: .builtIn)
        guard provider.availability().isAvailable else { return }
        let roots = [SearchRoot(url: Self.repoRoot, isMainFolder: true)]
        let index = WorkspaceNameIndex()
        let files = await WorkspaceSearchEngine.listFiles(roots: roots).map(\.relativePath)
        let others = [
            ChatContextCandidate(id: "problems", kind: .problems, title: "Current Problems (2)", detail: "Tasks.swift:12: error: missing return"),
            ChatContextCandidate(id: "output:t1", kind: .terminal, title: "Terminal · zsh", detail: "zsh")
        ]
        var inCandidates = [0, 0], suggested = [0, 0]
        for (draft, expected) in Self.cases {
            let old = Array(Self.pathWordRanking(draft, files: files).prefix(10))
            let new = Array(await index.rankedFiles(for: draft, roots: roots).prefix(10).map(\.relativePath))
            var line = "[CONTEXT] \(draft)"
            for (i, list) in [old, new].enumerated() {
                if Self.rank(of: expected, in: list) != nil { inCandidates[i] += 1 }
                let candidates = others + list.map {
                    ChatContextCandidate(id: "file:\($0)", kind: .file, title: ($0 as NSString).lastPathComponent, detail: $0)
                }
                let picks = await provider.suggestChatContext(ChatContextSuggestionRequest(draft: draft, candidates: candidates))
                let pickedPaths = picks.compactMap { $0.candidateID.hasPrefix("file:") ? String($0.candidateID.dropFirst(5)) : nil }
                let hit = Self.rank(of: expected, in: pickedPaths) != nil
                if hit { suggested[i] += 1 }
                line += "\n[CONTEXT]   \(i == 0 ? "path-word" : "grounded"): candidate=\(Self.fmt(Self.rank(of: expected, in: list))) suggested=\(hit) picks=\(picks.map(\.candidateID))"
            }
            print(line)
        }
        let n = Self.cases.count
        print("[CONTEXT] SUMMARY expected file among 10 candidates: path-word=\(inCandidates[0])/\(n) grounded=\(inCandidates[1])/\(n)")
        print("[CONTEXT] SUMMARY model suggested expected file: path-word=\(suggested[0])/\(n) grounded=\(suggested[1])/\(n)")
    }
}
