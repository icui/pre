import Foundation
import Testing
@testable import EditorCore

@Suite("Interface intelligence (AFM3 & curated ranking)")
struct InterfaceIntelligenceTests {
    // MARK: - Curated Sidebar Ranking

    @Test("Curated sidebar ranking prioritizes build errors, unsaved edits, git changes, recently closed, and commits with reasons")
    func curatedSidebarSignalPriority() {
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let candidates: [SidebarRankingCandidate] = [
            SidebarRankingCandidate(id: "commit:1", kind: .commit, title: "Fix typo", sequenceIndex: 1),
            SidebarRankingCandidate(id: "file:closed", kind: .file, title: "Old.swift", closedAt: now.addingTimeInterval(-120)),
            SidebarRankingCandidate(id: "file:git", kind: .file, title: "Changed.swift", gitStatus: "M"),
            SidebarRankingCandidate(id: "file:edited", kind: .file, title: "Edited.swift", editRecencyRank: 5),
            SidebarRankingCandidate(id: "file:unsaved", kind: .file, title: "Draft.swift", isUnsaved: true),
            SidebarRankingCandidate(id: "file:broken", kind: .file, title: "Parser.swift", buildErrorCount: 2, buildTaskLabel: "Build Pre")
        ]

        let request = SidebarRankingRequest(
            workspaceName: "pre",
            activeBuildErrorCount: 2,
            mode: .entries,
            candidates: candidates,
            referenceDate: now
        )
        let result = CuratedSidebarRanker.rank(request)

        #expect(result.usedModel == false)
        #expect(result.orderedIDs == [
            "file:broken",
            "file:unsaved",
            "file:edited",
            "file:git",
            "file:closed",
            "commit:1"
        ])
        #expect(result.reasons["file:broken"] == "2 build errors · Build Pre")
        #expect(result.reasons["file:unsaved"] == "Unsaved edits")
        #expect(result.reasons["file:edited"] == "Recently edited")
        #expect(result.reasons["file:git"] == "Modified in Git")
        #expect(result.reasons["file:closed"] == "Closed 2m ago")
        #expect(result.reasons["commit:1"] == "Recent commit")
    }

    @Test("Model smart boost reorders existing candidates, ignores invented IDs, and keeps past terminals in closing order")
    func modelBoostNeverInventsAndPreservesHistoryOrder() async {
        let candidates: [SidebarRankingCandidate] = [
            SidebarRankingCandidate(id: "file:a", kind: .file, title: "A.swift", activityRank: 3),
            SidebarRankingCandidate(id: "file:b", kind: .file, title: "B.swift", activityRank: 2),
            SidebarRankingCandidate(id: "file:c", kind: .file, title: "C.swift", activityRank: 1),
            SidebarRankingCandidate(id: "terminal-history:newest", kind: .terminal, title: "swift test", sequenceIndex: 0),
            SidebarRankingCandidate(id: "terminal-history:older", kind: .terminal, title: "zsh", sequenceIndex: 1)
        ]

        let fixture = FixtureInterfaceIntelligence(
            sidebarBoost: .init(
                orderedIDs: [
                    "file:invented-ghost",
                    "file:c",
                    "terminal-history:older",
                    "terminal-history:newest"
                ],
                reasons: [
                    "file:invented-ghost": "Should be discarded",
                    "file:c": "Directly referenced by active search\nwith newline"
                ]
            )
        )

        let request = SidebarRankingRequest(workspaceName: "pre", mode: .entries, candidates: candidates)
        let result = await fixture.rankSidebar(request)

        #expect(result.usedModel == true)
        #expect(result.orderedIDs.count == candidates.count)
        #expect(!result.orderedIDs.contains("file:invented-ghost"))
        #expect(result.reasons["file:invented-ghost"] == nil)
        #expect(result.orderedIDs.first == "file:c")
        #expect(result.reasons["file:c"] == "Directly referenced by active search with newline")

        // Past terminals stay newest-closed first even though fixture tried to invert them.
        let newestIdx = result.orderedIDs.firstIndex(of: "terminal-history:newest")!
        let olderIdx = result.orderedIDs.firstIndex(of: "terminal-history:older")!
        #expect(newestIdx < olderIdx)
    }

    @Test("DynamicSidebarOrder respects preferredOrder when idle and defers completely while heldOrder is active")
    func dynamicSidebarOrderDefersWhileHeld() {
        var order = DynamicSidebarOrder()
        let a = SmartEntry(id: "file:a", kind: .file, title: "A.swift")
        let b = SmartEntry(id: "file:b", kind: .file, title: "B.swift")
        let c = SmartEntry(id: "file:c", kind: .file, title: "C.swift")
        order.record(a.id)
        order.record(b.id)

        // When sidebar is held (pointer/focus inside), preferredOrder must not move rows.
        let held = order.sorted(
            [a, b, c],
            mode: .groups,
            custom: [],
            heldOrder: ["file:b", "file:a", "file:c"],
            preferredOrder: ["file:c", "file:a", "file:b"]
        )
        #expect(held.map(\.id) == ["file:b", "file:a", "file:c"])

        // Once pointer/focus leaves (heldOrder == nil), preferredOrder takes effect.
        let released = order.sorted(
            [a, b, c],
            mode: .groups,
            custom: [],
            heldOrder: nil,
            preferredOrder: ["file:c", "file:a", "file:b"]
        )
        #expect(released.map(\.id) == ["file:c", "file:a", "file:b"])
    }

    @Test("Entries missing from preferredOrder (just opened) rank first and survive visible-row limits")
    func newlyOpenedEntriesSkipStaleBoost() {
        var order = DynamicSidebarOrder()
        let a = SmartEntry(id: "file:a", kind: .file, title: "A.swift")
        let b = SmartEntry(id: "file:b", kind: .file, title: "B.swift")
        let c = SmartEntry(id: "file:c", kind: .file, title: "C.swift")
        let folder = SmartEntry(id: "folder:/x", kind: .folder, title: "x")
        order.record(a.id)
        order.record(b.id)
        order.record(c.id)
        order.record(folder.id)
        for mode in [DynamicSidebarMode.groups, .entries] {
            let sorted = order.sorted([a, b, c, folder], mode: mode, custom: [], limits: [.files: 2],
                                      preferredOrder: ["file:a", "file:b"])
            #expect(sorted.map(\.id) == ["folder:/x", "file:c", "file:a"])
        }
    }

    @Test("A commit that arrived after the boost takes its group's place, newest first, without moving the group")
    func newCommitTakesGroupPlace() {
        var order = DynamicSidebarOrder()
        let file = SmartEntry(id: "file:a", kind: .file, title: "A.swift")
        let old = SmartEntry(id: "commit:old", kind: .commit, title: "Old")
        let new = SmartEntry(id: "commit:new", kind: .commit, title: "New")
        order.record(file.id)
        for mode in [DynamicSidebarMode.groups, .entries] {
            // Commits arrive newest first; the boost listed only the old one, after the file.
            let sorted = order.sorted([file, new, old], mode: mode, custom: [], limits: [.commits: 2],
                                      preferredOrder: ["file:a", "commit:old"])
            #expect(sorted.map(\.id) == ["file:a", "commit:new", "commit:old"])
        }
    }

    @Test("Unsaved and suggested entries don't count toward row limits; priority entries fill limited rows first")
    func rowLimitExemptionsAndPriority() {
        var order = DynamicSidebarOrder()
        let files = (1...4).map { SmartEntry(id: "file:\($0)", kind: .file, title: "\($0).swift") }
        let commits = (1...3).map { SmartEntry(id: "commit:\($0)", kind: .commit, title: "C\($0)") }
        for file in files.reversed() { order.record(file.id) } // file:1 most recent
        let ids = order.sorted(files + commits, mode: .entries, custom: [], limits: [.files: 2, .commits: 1],
                               unlimitedIDs: ["file:4", "commit:3"], priorityIDs: ["file:3"]).map(\.id)
        // file:3 (priority) and file:1 (most recent) fill the two rows; file:4 (unsaved) is extra.
        #expect(Set(ids.filter { $0.hasPrefix("file:") }) == ["file:1", "file:3", "file:4"])
        // Commits keep the newest plus the suggested one.
        #expect(Set(ids.filter { $0.hasPrefix("commit:") }) == ["commit:1", "commit:3"])
    }

    @Test("Sidebar extras keep at most one listed hidden entry per group, each with a reason")
    func sidebarExtrasValidation() {
        let hidden: [SidebarExtrasRequest.Hidden] = [
            .init(group: .files, candidate: SidebarRankingCandidate(id: "file:a", kind: .file, title: "A")),
            .init(group: .files, candidate: SidebarRankingCandidate(id: "file:b", kind: .file, title: "B")),
            .init(group: .commits, candidate: SidebarRankingCandidate(id: "commit:x", kind: .commit, title: "X"))
        ]
        let request = SidebarExtrasRequest(workspaceName: "pre", hidden: hidden)
        let extras = SidebarExtrasValidator.validate(
            [("file:b", "Touches the failing parser"), ("file:a", "Also related"), ("commit:x", "  "), ("file:zzz", "Invented")],
            for: request)
        #expect(extras == ["file:b": "Touches the failing parser"])
    }

    // MARK: - Unified Input Intent Classification & Validation

    private func sampleIntentRequest(
        query: String,
        isGitRepo: Bool = true
    ) -> IntentPreviewRequest {
        IntentPreviewRequest(
            query: query,
            workspaceName: "pre",
            activeFileName: "Tasks.swift",
            isGitRepo: isGitRepo,
            hasGitChanges: isGitRepo,
            gitBranch: isGitRepo ? "main" : nil,
            availableCommands: [
                IntentCandidateCommand(id: "toggleWordWrap", title: "Wrap Lines", category: "View"),
                IntentCandidateCommand(id: "newWorktree", title: "New Worktree…", category: "Workspace")
            ],
            availableTasks: [
                IntentCandidateTask(label: "Build Pre", source: "Workspace", commandPreview: "scripts/build-app.sh")
            ],
            availableSettings: IntentCandidateSetting.from(
                registry: .builtIn,
                resolved: ResolvedSettings()
            )
        )
    }

    @Test("Explicit prefixes and bare line numbers bypass the model completely")
    func prefixAndLineNumberBypassModel() async {
        let fixture = FixtureInterfaceIntelligence(
            defaultIntent: RawIntentProposal(kind: .terminalCommand, payload: "echo hi", reason: "Should not run")
        )

        #expect(!IntentPreviewRequest.isEligibleFreeFormQuery("$ ls -la"))
        #expect(!IntentPreviewRequest.isEligibleFreeFormQuery("/wrap"))
        #expect(!IntentPreviewRequest.isEligibleFreeFormQuery(":42"))
        #expect(!IntentPreviewRequest.isEligibleFreeFormQuery("42"))
        #expect(!IntentPreviewRequest.isEligibleFreeFormQuery("42:7"))
        #expect(!IntentPreviewRequest.isEligibleFreeFormQuery("ab"))
        #expect(IntentPreviewRequest.isEligibleFreeFormQuery("build the app"))

        #expect(await fixture.classifyIntent(sampleIntentRequest(query: "$ ls -la")) == nil)
        #expect(await fixture.classifyIntent(sampleIntentRequest(query: "/wrap")) == nil)
        #expect(await fixture.classifyIntent(sampleIntentRequest(query: "42:3")) == nil)
    }

    @Test("Intent preview validates commands, tasks, terminal commands, commits, searches, and editable settings")
    func intentPreviewAllTargetTypes() async {
        let fixture = FixtureInterfaceIntelligence(
            intentByQuery: [
                "wrap long lines": RawIntentProposal(kind: .command, targetID: "toggleWordWrap", reason: "Toggles soft wrap"),
                "build the app": RawIntentProposal(kind: .task, targetID: "Build Pre", reason: "Runs workspace build task"),
                "check disk space": RawIntentProposal(kind: .terminalCommand, payload: "df -h", reason: "Shows disk usage"),
                "commit fix parser": RawIntentProposal(kind: .commitMessage, payload: "Fix parser", reason: "Prefills commit message"),
                "where is tasks.json parsed": RawIntentProposal(kind: .findInFiles, payload: "tasks.json", includeGlob: "*.swift", reason: "Finds tasks.json references"),
                "set font size to 15": RawIntentProposal(kind: .settingChange, targetID: "editor.fontSize", payload: "15", settingScope: "workspace", reason: "Updates editor font size")
            ]
        )

        let cmd = await fixture.classifyIntent(sampleIntentRequest(query: "wrap long lines"))
        #expect(cmd?.action == .command(commandID: "toggleWordWrap", title: "Wrap Lines"))

        let task = await fixture.classifyIntent(sampleIntentRequest(query: "build the app"))
        #expect(task?.action == .task(label: "Build Pre"))

        let term = await fixture.classifyIntent(sampleIntentRequest(query: "check disk space"))
        #expect(term?.action == .terminalCommand(command: "df -h"))

        let commit = await fixture.classifyIntent(sampleIntentRequest(query: "commit fix parser"))
        #expect(commit?.action == .commitMessage(message: "Fix parser"))

        let search = await fixture.classifyIntent(sampleIntentRequest(query: "where is tasks.json parsed"))
        #expect(search?.action == .findInFiles(query: SearchQuery(pattern: "tasks.json", includeGlobs: ["*.swift"])))

        let setting = await fixture.classifyIntent(sampleIntentRequest(query: "set font size to 15"))
        #expect(setting?.action == .settingChange(key: "editor.fontSize", value: .double(15), scope: .workspace))
    }

    @Test("Chat message intent targets a listed active chat, else a new chat, and sends the typed words")
    func chatMessageIntent() {
        let chats = [IntentCandidateChat(id: "chat:1", title: "Parser crash")]
        let typed = "why does the parser skip empty lines"
        let request = IntentPreviewRequest(query: typed, workspaceName: "pre", availableChats: chats)

        let existing = IntentPreviewValidator.validate(
            RawIntentProposal(kind: .chatMessage, targetID: "parser crash"), against: request)
        #expect(existing?.action == .chatMessage(message: typed, chatID: "chat:1"))
        #expect(existing?.confirmLabel == "Send")

        // An unknown chat title never invents a chat; the message starts a new one.
        let unknown = IntentPreviewValidator.validate(
            RawIntentProposal(kind: .chatMessage, targetID: "Release notes"), against: request)
        #expect(unknown?.action == .chatMessage(message: typed, chatID: nil))

        // The model's payload never replaces the typed words, even a shortened copy of them.
        let rewritten = IntentPreviewValidator.validate(
            RawIntentProposal(kind: .chatMessage, payload: "Explain lexer"), against: request)
        #expect(rewritten?.action == .chatMessage(message: typed, chatID: nil))
        let shortened = IntentPreviewValidator.validate(
            RawIntentProposal(kind: .chatMessage, payload: "parser"), against: request)
        #expect(shortened?.action == .chatMessage(message: typed, chatID: nil))
    }

    @Test("Intent validator rejects invented commands/tasks, readOnly settings, bad types, and commits outside Git repos")
    func intentValidatorSafetyChecks() {
        let request = sampleIntentRequest(query: "anything", isGitRepo: true)

        // Unknown command
        #expect(IntentPreviewValidator.validate(
            RawIntentProposal(kind: .command, targetID: "deleteEverything"),
            against: request
        ) == nil)

        // Unknown task
        #expect(IntentPreviewValidator.validate(
            RawIntentProposal(kind: .task, targetID: "Nonexistent Task"),
            against: request
        ) == nil)

        // readOnly safeguard setting (environment.pathOverride & agent.claude.binary)
        #expect(IntentPreviewValidator.validate(
            RawIntentProposal(kind: .settingChange, targetID: "environment.pathOverride", payload: "/tmp/evil"),
            against: request
        ) == nil)
        #expect(IntentPreviewValidator.validate(
            RawIntentProposal(kind: .settingChange, targetID: "agent.claude.binary", payload: "/tmp/evil"),
            against: request
        ) == nil)

        // Out-of-range / wrong type setting
        #expect(IntentPreviewValidator.validate(
            RawIntentProposal(kind: .settingChange, targetID: "editor.tabSize", payload: "not-a-number"),
            against: request
        ) == nil)
        #expect(IntentPreviewValidator.validate(
            RawIntentProposal(kind: .settingChange, targetID: "editor.tabSize", payload: "999"),
            against: request
        ) == nil)

        // Global-only setting forced to global scope even if model asks for workspace
        let globalOnly = IntentPreviewValidator.validate(
            RawIntentProposal(kind: .settingChange, targetID: "intelligence.enabled", payload: "false", settingScope: "workspace"),
            against: request
        )
        #expect(globalOnly?.action == .settingChange(key: "intelligence.enabled", value: .bool(false), scope: .global))

        // Commit message rejected outside Git repos
        let nonRepoRequest = sampleIntentRequest(query: "commit hello", isGitRepo: false)
        #expect(IntentPreviewValidator.validate(
            RawIntentProposal(kind: .commitMessage, payload: "hello"),
            against: nonRepoRequest
        ) == nil)
    }

    // MARK: - Find in Files Proposals & Result Reordering

    @Test("Natural-language query detector distinguishes developer questions from identifiers and regexes")
    func naturalLanguageFindQueryHeuristic() {
        #expect(WorkspaceSearchEngine.looksLikeNaturalLanguageQuery("where do we parse tasks.json"))
        #expect(WorkspaceSearchEngine.looksLikeNaturalLanguageQuery("how are worktrees created?"))
        #expect(WorkspaceSearchEngine.looksLikeNaturalLanguageQuery("find settings validation errors"))
        #expect(!WorkspaceSearchEngine.looksLikeNaturalLanguageQuery("TaskDefinition"))
        #expect(!WorkspaceSearchEngine.looksLikeNaturalLanguageQuery("parse tasks"))
        #expect(!WorkspaceSearchEngine.looksLikeNaturalLanguageQuery("where do we parse tasks.json", isRegex: true))
        #expect(!WorkspaceSearchEngine.looksLikeNaturalLanguageQuery("func parse(input: String) -> Bool"))
    }

    @Test("Search proposal validation sanitizes regexes and globs; result reordering never invents files")
    func searchProposalAndReordering() async {
        // Invalid regex falls back to literal rather than crashing or failing silently.
        let sanitized = SearchProposalValidator.validate(
            question: "find broken regex",
            pattern: "[unclosed",
            isRegex: true,
            isCaseSensitive: false,
            isWholeWord: false,
            includeGlobs: ["*.swift, Sources/**"],
            excludeGlobs: ["Tests/**"],
            respectGitignore: true,
            explanation: "Finds matching Swift files"
        )
        #expect(sanitized?.proposedQuery.isRegex == false)
        #expect(sanitized?.proposedQuery.includeGlobs == ["*.swift", "Sources/**"])
        #expect(sanitized?.proposedQuery.excludeGlobs == ["Tests/**"])

        let root = URL(filePath: "/tmp/pre-repo")
        let fileA = SearchFileResult(
            rootURL: root,
            rootLabel: "pre-repo",
            fileURL: root.appending(path: "Tests/TasksTests.swift"),
            relativePath: "Tests/TasksTests.swift",
            matches: [SearchMatch(line: 10, column: 1, utf16Length: 10, previewText: "test tasks.json", previewMatchStart: 5, previewMatchLength: 10)]
        )
        let fileB = SearchFileResult(
            rootURL: root,
            rootLabel: "pre-repo",
            fileURL: root.appending(path: "Sources/EditorCore/Tasks.swift"),
            relativePath: "Sources/EditorCore/Tasks.swift",
            matches: [SearchMatch(line: 42, column: 1, utf16Length: 10, previewText: "func parseTasksJSON()", previewMatchStart: 5, previewMatchLength: 10)]
        )

        let fixture = FixtureInterfaceIntelligence(
            searchProposalByQuestion: [
                "where do we parse tasks.json": SearchQueryProposal(
                    question: "where do we parse tasks.json",
                    proposedQuery: SearchQuery(pattern: "tasks\\.json|TasksFile", isRegex: true, includeGlobs: ["*.swift"]),
                    explanation: "Searches Swift files for tasks.json parsing"
                )
            ],
            searchReordering: SearchModelReordering(
                orderedKeys: ["/tmp/pre-repo/Ghost.swift", fileB.modelKey],
                reasons: [
                    "/tmp/pre-repo/Ghost.swift": "Invented",
                    fileB.modelKey: "Defines parseTasksJSON implementation"
                ]
            )
        )

        let proposal = await fixture.proposeSearch(SearchProposalRequest(
            question: "where do we parse tasks.json",
            workspaceName: "pre"
        ))
        #expect(proposal?.proposedQuery.pattern == "tasks\\.json|TasksFile")
        #expect(proposal?.proposedQuery.isRegex == true)

        let context = SearchModelContext.build(query: SearchQuery(pattern: "tasks.json"), results: [fileA, fileB])
        let reordering = await fixture.reorderSearchResults(SearchReorderRequest(context: context))
        #expect(reordering != nil)
        #expect(reordering?.orderedKeys == [fileB.modelKey])

        let applied = reordering!.apply(to: [fileA, fileB])
        #expect(applied.map { $0.result.relativePath } == [
            "Sources/EditorCore/Tasks.swift",
            "Tests/TasksTests.swift"
        ])
        #expect(applied[0].reason == "Defines parseTasksJSON implementation")
    }

    // MARK: - Model Unavailable & Disabled Fallbacks

    @Test("Unavailable and settings-disabled providers fall back cleanly to curated ranking and omit model surfaces")
    func unavailableAndDisabledFallback() async {
        let disabled: any InterfaceIntelligenceProvider = CuratedInterfaceIntelligence(availability: .disabledInSettings)
        let unavailable: any InterfaceIntelligenceProvider = FixtureInterfaceIntelligence.unavailable(.appleIntelligenceNotEnabled)

        let sidebarReq = SidebarRankingRequest(
            workspaceName: "pre",
            candidates: [
                SidebarRankingCandidate(id: "file:a", kind: .file, title: "A.swift"),
                SidebarRankingCandidate(id: "file:b", kind: .file, title: "B.swift", isUnsaved: true)
            ]
        )
        let intentReq = sampleIntentRequest(query: "build the app")
        let searchReq = SearchProposalRequest(question: "where do we parse tasks.json", workspaceName: "pre")
        let context = SearchModelContext(
            query: SearchQuery(pattern: "foo"),
            files: [
                SearchModelFileSummary(key: "/tmp/pre-repo/A.swift", relativePath: "A.swift", rootLabel: "pre", matchCount: 1, sampleLines: []),
                SearchModelFileSummary(key: "/tmp/pre-repo/B.swift", relativePath: "B.swift", rootLabel: "pre", matchCount: 1, sampleLines: [])
            ]
        )
        let reorderReq = SearchReorderRequest(context: context)

        for provider in [disabled, unavailable] {
            #expect(!provider.availability().isAvailable)
            let ranked = await provider.rankSidebar(sidebarReq)
            #expect(ranked.usedModel == false)
            #expect(ranked.orderedIDs == ["file:b", "file:a"])
            #expect(await provider.classifyIntent(intentReq) == nil)
            #expect(await provider.proposeSearch(searchReq) == nil)
            #expect(await provider.reorderSearchResults(reorderReq) == nil)
        }
    }

    // MARK: - Opt-in Live AFM3 Scenario Benchmark (`PRE_LIVE_AFM3=1`)

    @Test(
        "Live AFM3 scenario benchmark across all three intelligence surfaces",
        .enabled(if: ProcessInfo.processInfo.environment["PRE_LIVE_AFM3"] == "1")
    )
    func liveAFM3ScenarioBenchmark() async {
        let provider = AFM3InterfaceIntelligence(
            registry: .builtIn,
            debugLog: { print("[AFM3] \($0)") }
        )
        let availability = provider.availability()
        print("[BENCH] availability=\(availability.statusSummary) available=\(availability.isAvailable)")
        guard availability.isAvailable else { return }

        // 1. Sidebar Smart Boost
        let sidebarReq = SidebarRankingRequest(
            workspaceName: "pre",
            focusedEntryID: "file:Tasks.swift",
            focusedEntryTitle: "Tasks.swift",
            activeBuildErrorCount: 2,
            mode: .groups,
            candidates: [
                SidebarRankingCandidate(id: "file:README.md", kind: .file, title: "README.md", activityRank: 5),
                SidebarRankingCandidate(id: "file:Tasks.swift", kind: .file, title: "Tasks.swift", isOpenInMainArea: true, isFocusedInMainArea: true, isUnsaved: true, gitStatus: "M", activityRank: 10, editRecencyRank: 10),
                SidebarRankingCandidate(id: "file:TasksTests.swift", kind: .file, title: "TasksTests.swift", gitStatus: "M", activityRank: 4, buildErrorCount: 2, buildTaskLabel: "Run Tests"),
                SidebarRankingCandidate(id: "file:PaneSurfaces.swift", kind: .file, title: "PaneSurfaces.swift", gitStatus: "M", activityRank: 6),
                SidebarRankingCandidate(id: "file:SettingsView.swift", kind: .file, title: "SettingsView.swift", activityRank: 3, closedAt: Date().addingTimeInterval(-30))
            ]
        )
        let t0 = ContinuousClock.now
        let ranked1 = await provider.rankSidebar(sidebarReq)
        let dt1 = t0.duration(to: .now)
        let t0b = ContinuousClock.now
        let ranked2 = await provider.rankSidebar(sidebarReq)
        let dt1b = t0b.duration(to: .now)
        print("[BENCH] sidebar usedModel=\(ranked1.usedModel) ms=\(ranked1.latencyMilliseconds) wall=\(dt1) cached=\(dt1b) order=\(ranked1.orderedIDs)")
        for id in ranked1.orderedIDs {
            print("[BENCH]   sidebar reason \(id): \(ranked1.reasons[id] ?? "-")")
        }
        #expect(Set(ranked1.orderedIDs) == Set(sidebarReq.candidates.map { $0.id }))
        #expect(ranked1.orderedIDs == ranked2.orderedIDs)

        // 2. Intent Preview Scenarios (realistic workspace commands, tasks, and editable settings)
        let settingsHelp = IntentCandidateCommand(id: "help.06-settings", title: "Read help: Settings and highlighting", category: "Help")
        let benchCommands: [IntentCandidateCommand] = [
            settingsHelp,
            IntentCandidateCommand(id: "settings", title: "Settings…", category: "Pre"),
            IntentCandidateCommand(id: "findInFiles", title: "Find in Files…", category: "Edit"),
            IntentCandidateCommand(id: "showProblems", title: "Show Problems", category: "Tasks"),
            IntentCandidateCommand(id: "configureTasks", title: "Configure Tasks…", category: "Tasks"),
            IntentCandidateCommand(id: "newTerminal", title: "New Terminal", category: "File"),
            IntentCandidateCommand(id: "newWorktree", title: "New Worktree…", category: "Git"),
            IntentCandidateCommand(id: "toggleWordWrap", title: "Toggle Word Wrap", category: "View"),
            IntentCandidateCommand(id: "toggleComment", title: "Toggle Comment", category: "Edit"),
            IntentCandidateCommand(id: "save", title: "Save", category: "File"),
            IntentCandidateCommand(id: "newFile", title: "New File…", category: "File")
        ]
        let benchTasks: [IntentCandidateTask] = [
            IntentCandidateTask(label: "Build Pre", source: "Workspace", commandPreview: "scripts/build-app.sh"),
            IntentCandidateTask(label: "Run Tests", source: "Workspace", commandPreview: "scripts/test.sh --no-parallel")
        ]
        let benchSettings = IntentCandidateSetting.from(registry: .builtIn, resolved: ResolvedSettings())
        let helpQuestion = "How do I change the editor font size in Pre?"
        let scenarios: [String] = [
            helpQuestion,
            "build the app",
            "run the test suite",
            "make font size 15",
            "turn on word wrap",
            "commit fix sidebar ranking",
            "where do we parse tasks.json",
            "list files in terminal",
            "open settings",
            "set claude cli path to /usr/local/bin/claude",
            "hello there"
        ]
        for query in scenarios {
            let req = IntentPreviewRequest(
                query: query,
                workspaceName: "pre",
                activeFileName: "Tasks.swift",
                isGitRepo: true,
                hasGitChanges: true,
                gitBranch: "main",
                availableCommands: benchCommands,
                availableTasks: benchTasks,
                availableSettings: benchSettings
            )
            await provider.prewarmIntentClassifier(for: req)
            try? await Task.sleep(for: .milliseconds(350))
            let start = ContinuousClock.now
            let preview = await provider.classifyIntent(req)
            let elapsed = start.duration(to: .now)
            if query == helpQuestion {
                #expect(preview?.action == .command(commandID: settingsHelp.id, title: settingsHelp.title))
            }
            if let preview {
                print("[BENCH] intent \"\(query)\" -> \(preview.action) | title=\"\(preview.title)\" | reason=\"\(preview.reason)\" | ms=\(preview.latencyMilliseconds) wall=\(elapsed)")
            } else {
                print("[BENCH] intent \"\(query)\" -> nil | wall=\(elapsed)")
            }
        }

        // 3. Find in Files Search Proposal
        let searchQuestions = [
            "where do we parse tasks.json",
            "find sidebar swipe close handling"
        ]
        for q in searchQuestions {
            let req = SearchProposalRequest(
                question: q,
                workspaceName: "pre",
                topLevelEntries: ["Package.swift", "PLAN.md", "Sources/", "Tests/", "scripts/"],
                commonExtensions: [".swift", ".md", ".sh", ".json"]
            )
            await provider.prewarmSearchProposal(for: req)
            try? await Task.sleep(for: .milliseconds(350))
            let start = ContinuousClock.now
            let proposal = await provider.proposeSearch(req)
            let elapsed = start.duration(to: .now)
            if let proposal {
                let clauses = proposal.clauses.map(\.badgeLabel).joined(separator: " | ")
                print("[BENCH] searchProposal \"\(q)\" -> clauses=[\(clauses)] scope=\(proposal.proposedQuery.contentScope.rawValue) git=\(proposal.proposedQuery.gitScope.rawValue) globs=\(proposal.proposedQuery.includeGlobs) | \(proposal.explanation) | wall=\(elapsed)")
            } else {
                print("[BENCH] searchProposal \"\(q)\" -> nil | wall=\(elapsed)")
            }
        }

        // 4. Find in Files Result Reordering
        let root = URL(filePath: "/Users/ccui/Documents/pre")
        let files = [
            SearchFileResult(
                rootURL: root,
                rootLabel: "pre",
                fileURL: root.appending(path: "README.md"),
                relativePath: "README.md",
                matches: [SearchMatch(line: 12, column: 1, utf16Length: 10, previewText: "Define workspace tasks in .pre/tasks.json.", previewMatchStart: 31, previewMatchLength: 10)]
            ),
            SearchFileResult(
                rootURL: root,
                rootLabel: "pre",
                fileURL: root.appending(path: "Tests/EditorCoreTests/TasksTests.swift"),
                relativePath: "Tests/EditorCoreTests/TasksTests.swift",
                matches: [SearchMatch(line: 25, column: 1, utf16Length: 10, previewText: "@Test func loadsWorkspaceTasksJSON()", previewMatchStart: 25, previewMatchLength: 10)]
            ),
            SearchFileResult(
                rootURL: root,
                rootLabel: "pre",
                fileURL: root.appending(path: "Sources/EditorCore/Tasks.swift"),
                relativePath: "Sources/EditorCore/Tasks.swift",
                matches: [
                    SearchMatch(line: 180, column: 1, utf16Length: 10, previewText: "public static func load(url: URL, source: TaskSource) -> TasksLoadResult", previewMatchStart: 19, previewMatchLength: 4),
                    SearchMatch(line: 210, column: 1, utf16Length: 10, previewText: "/// Parses `.pre/tasks.json` (JSONC) into validated TaskDefinition entries.", previewMatchStart: 16, previewMatchLength: 10)
                ]
            )
        ]
        let ctx = SearchModelContext.build(query: SearchQuery(pattern: "tasks.json"), results: files)
        let reorderReq = SearchReorderRequest(originalQuestion: "where do we parse tasks.json", context: ctx)
        let tReorder = ContinuousClock.now
        let reordering = await provider.reorderSearchResults(reorderReq)
        let dtReorder = tReorder.duration(to: .now)
        if let reordering {
            let applied = reordering.apply(to: files)
            print("[BENCH] searchReorder wall=\(dtReorder) order=\(applied.map { $0.result.relativePath })")
            for item in applied {
                print("[BENCH]   reorder reason \(item.result.relativePath): \(item.reason ?? "-")")
            }
        } else {
            print("[BENCH] searchReorder -> nil | wall=\(dtReorder)")
        }
    }

    @Test("intelligence.intentAutoTrigger defaults to true, is global-only, and allows model proposals")
    func intentAutoTriggerSettingSchema() {
        let resolved = ResolvedSettings()
        #expect(resolved.bool(for: .intelligenceIntentAutoTrigger) == true)

        let descriptor = SettingsRegistry.builtIn.descriptor(forKey: SettingKey.intelligenceIntentAutoTrigger.rawValue)
        #expect(descriptor != nil)
        #expect(descriptor?.scope == .global)
        #expect(descriptor?.agentPolicy == .proposeChange)
        #expect(descriptor?.defaultValue == .bool(true))

        let req = sampleIntentRequest(query: "turn off auto predict intent")
        let proposed = IntentPreviewValidator.validate(
            RawIntentProposal(
                kind: .settingChange,
                targetID: SettingKey.intelligenceIntentAutoTrigger.rawValue,
                payload: "false",
                settingScope: "workspace"
            ),
            against: req
        )
        #expect(proposed?.action == .settingChange(
            key: SettingKey.intelligenceIntentAutoTrigger.rawValue,
            value: .bool(false),
            scope: .global
        ))
    }

    @Test func searchPlanValidatorDeduplicatesAndFallsBackInvalidRegex() {
        let proposal = SearchProposalValidator.validatePlan(
            question: "find sidebar swipe",
            clauses: [
                SearchPlanClause(tool: .symbol, query: "SwipeTracker"),
                SearchPlanClause(tool: .symbol, query: "swipetracker"),
                SearchPlanClause(tool: .regex, query: "[invalid("),
                SearchPlanClause(tool: .path, query: "Sidebar"),
                SearchPlanClause(tool: .coOccurring, query: "swipe close"),
                SearchPlanClause(tool: .text, query: "extraFifthClause")
            ],
            contentScope: .code,
            gitScope: .modified,
            explanation: "Finds sidebar swipe handling"
        )
        #expect(proposal != nil)
        #expect(proposal?.clauses.count == 4)
        #expect(proposal?.clauses[0].tool == .symbol)
        #expect(proposal?.clauses[1].tool == .text)
        #expect(proposal?.proposedQuery.contentScope == .code)
        // The question doesn't mention Git, so the model's Git filter is dropped.
        #expect(proposal?.proposedQuery.gitScope == .all)

        let gitQuestion = SearchProposalValidator.validatePlan(
            question: "where did I touch swipe in my uncommitted changes",
            clauses: [SearchPlanClause(tool: .text, query: "swipe")],
            gitScope: .modified,
            explanation: ""
        )
        #expect(gitQuestion?.proposedQuery.gitScope == .modified)
    }

    @Test func chatContextSuggestionsRejectInventedCandidatesAndUnavailableFallsBack() async {
        let candidates = [
            ChatContextCandidate(id: "problems", kind: .problems, title: "Current Problems (2)", detail: "Tasks.swift:42 error"),
            ChatContextCandidate(id: "file:/repo/Tasks.swift", kind: .file, title: "Tasks.swift", detail: "Sources/Tasks.swift")
        ]
        let req = ChatContextSuggestionRequest(draft: "fix the build error in Tasks.swift", candidates: candidates)

        let validated = ChatContextSuggestionValidator.validate([
            ("invented:file", "Hallucinated file"),
            ("problems", "Contains the current build error"),
            ("problems", "Duplicate entry"),
            ("file:/repo/Tasks.swift", "Mentioned directly in your draft")
        ], for: req)
        #expect(validated.map(\.candidateID) == ["problems", "file:/repo/Tasks.swift"])

        let unavailable = CuratedInterfaceIntelligence(availability: .unavailable(.appleIntelligenceNotEnabled))
        #expect(await unavailable.suggestChatContext(req).isEmpty)
        #expect(await unavailable.refineSearch(SearchRefinementRequest(question: "where is x", previousClauses: [], samplePaths: [])) == nil)

        let fixture = FixtureInterfaceIntelligence(chatContextSuggestions: [
            ChatContextSuggestion(candidateID: "file:/repo/Tasks.swift", reason: "Matches draft"),
            ChatContextSuggestion(candidateID: "nonexistent", reason: "Should be dropped")
        ])
        let suggested = await fixture.suggestChatContext(req)
        #expect(suggested.map(\.candidateID) == ["file:/repo/Tasks.swift"])
    }
}
