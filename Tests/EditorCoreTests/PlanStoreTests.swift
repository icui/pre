import Foundation
import Testing
@testable import EditorCore
@testable import PreAgents

@Suite struct PlanStoreTests {
    private func scratch(_ prefix: String = "pre-plan") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return FileNode.canonical(dir)
    }

    private func git(_ args: [String], in dir: URL) async -> ProcessOutput {
        let request = ProcessRequest(
            executable: "/usr/bin/git",
            arguments: ["--literal-pathspecs", "--no-pager"] + args,
            workingDirectory: dir,
            environmentAdditions: [
                "GIT_TERMINAL_PROMPT": "0",
                "LC_ALL": "C",
                "GIT_EDITOR": "true",
                "GIT_CONFIG_GLOBAL": "/dev/null",
                "GIT_AUTHOR_NAME": "Test User",
                "GIT_AUTHOR_EMAIL": "test@example.com",
                "GIT_COMMITTER_NAME": "Test User",
                "GIT_COMMITTER_EMAIL": "test@example.com",
            ]
        )
        return await ProcessRunner.shared.startBuffered(request).wait()
    }

    @Test func schemaRoundTripOneFilePerItemAndNoGeneratedMarkdown() throws {
        let workspace = try scratch()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let t0 = Date(timeIntervalSince1970: 1_800_000_000.123)
        let t1 = Date(timeIntervalSince1970: 1_800_000_010.456)
        let t2 = Date(timeIntervalSince1970: 1_800_000_020.789)

        let store = PlanStore(workspace: workspace)
        #expect(try PlanStore.load(from: store.planDirectory) == nil)
        #expect(store.planDirectory == FileNode.canonical(workspace.appending(path: ".pre/plan", directoryHint: .isDirectory)))
        #expect(!DiskChanges.url(PlanLocation.localStateDirectory(for: workspace), isAtOrUnder: store.planDirectory))

        try store.createPlan(
            goal: "Build a native macOS code editor",
            intent: "Folder-based editor with smart-entry sidebar and structured planning.",
            actor: .human,
            at: t0
        )
        #expect(FileManager.default.fileExists(atPath: workspace.appending(path: ".pre/.gitignore").path))

        try store.apply(
            .setCurrentState(
                summary: "Step 19c complete.",
                next: "Implement step 19f plan store.",
                needsHumanCheck: ["Confirm sidebar layout"]
            ),
            actor: .agent("claude"),
            at: t1
        )
        let stepA = try store.apply(
            .addStep(
                id: "5b",
                title: "Custom languages",
                instruction: "Add JSON language definitions.",
                completionCheck: "Tests pass.",
                notes: "Use extends.",
                status: .done,
                priority: .normal
            ),
            actor: .human,
            at: t1
        )
        #expect(stepA.createdID == "5b")

        let stepB = try store.apply(
            .addStep(
                id: "19f",
                title: "Plan store",
                instruction: "Build JSON store.",
                completionCheck: "Round trip passes.",
                status: .started,
                priority: .normal,
                blockerStepIDs: ["5b"],
                blockerNote: "Waiting on schema review"
            ),
            actor: .agent("codex"),
            at: t2
        )
        #expect(stepB.createdID == "19f")

        let doc = try store.apply(
            .addDoc(
                path: "./docs/../docs/DESIGN.md".replacingOccurrences(of: "docs/../", with: ""),
                title: "Design Spec",
                note: "Primary UI architecture",
                stepIDs: ["19f"]
            ),
            actor: .human,
            at: t2
        )
        #expect(doc.createdID == "design")

        let decision = try store.apply(
            .addDecision(
                title: "MCP-only for agents",
                body: "Use bundled pre-mcp instead of a separate CLI.",
                status: .decided,
                date: "2026-11-29",
                stepIDs: ["19f"]
            ),
            actor: .human,
            at: t2
        )
        #expect(decision.createdID == "dec-1")

        let question = try store.apply(
            .addOpenQuestion(
                question: "How should step 20 parallel runs queue?",
                notes: "Queue or isolate in a worktree.",
                stepIDs: ["19f"]
            ),
            actor: .agent("claude"),
            at: t2
        )
        #expect(question.createdID == "q-1")

        let log = try store.apply(
            .addLogEntry(
                title: "Designed plan store",
                date: "2026-11-29",
                stepIDs: ["19f"],
                body: "- Chose one JSON file per item.\n- No Markdown generated."
            ),
            actor: .agent("claude"),
            at: t2
        )
        #expect(log.createdID == "2026-11-29-1")

        // Verify one JSON file per item, no generated Markdown, and no persisted ops log.
        let expectedFiles = [
            "plan.json",
            "current-state.json",
            "steps/5b.json",
            "steps/19f.json",
            "docs/design.json",
            "decisions/dec-1.json",
            "questions/q-1.json",
            "log/2026-11-29-1.json",
        ]
        for rel in expectedFiles {
            #expect(FileManager.default.fileExists(atPath: store.planDirectory.appending(path: rel).path))
        }
        let enumerator = FileManager.default.enumerator(at: store.planDirectory, includingPropertiesForKeys: nil)
        var allPaths: [String] = []
        while let url = enumerator?.nextObject() as? URL {
            if !url.hasDirectoryPath { allPaths.append(url.lastPathComponent) }
        }
        #expect(!allPaths.contains(where: { $0.hasSuffix(".md") }))
        #expect(!allPaths.contains(where: { $0.contains("ops") }))

        // Fresh reload matches bit-for-bit (including normalized timestamps and actors).
        let reloaded = try #require(try PlanStore.load(from: store.planDirectory))
        #expect(reloaded == store.document)
        #expect(reloaded.overview.schemaVersion == PlanStore.schemaVersion)
        #expect(reloaded.overview.updatedBy == .human)
        #expect(reloaded.currentState.updatedBy == .agent("claude"))
        #expect(reloaded.step(id: "5b")?.updatedBy == .human)
        #expect(reloaded.step(id: "19f")?.updatedBy == .agent("codex"))

        // Reloading unchanged disk preserves the in-memory undo stack.
        let undoCountBeforeReload = store.undoCount
        #expect(try store.reload() == false)
        #expect(store.undoCount == undoCountBeforeReload)
    }

    @Test func allOperationsAndInMemoryUndoRedo() throws {
        let workspace = try scratch()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let store = PlanStore(workspace: workspace)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        try store.createPlan(goal: "Initial goal", intent: "Initial intent", actor: .human, at: t0)

        // Overview edits + undo/redo
        let t1 = Date(timeIntervalSince1970: 1_800_000_001)
        try store.apply(.setGoal("Updated goal"), actor: .agent("claude"), at: t1)
        #expect(store.document?.overview.goal == "Updated goal")
        #expect(store.document?.overview.updatedBy == .agent("claude"))
        #expect(store.document?.overview.updatedAt == t1)
        #expect(store.document?.currentState.updatedAt == t0) // untouched item keeps timestamp

        // No-op does not change undo stack or timestamps
        let noop = try store.apply(.setGoal("Updated goal"), actor: .human, at: Date(timeIntervalSince1970: 1_800_000_002))
        #expect(!noop.didChange)
        #expect(store.undoCount == 1)
        #expect(store.document?.overview.updatedBy == .agent("claude"))

        try store.apply(.setIntent("New intent"), actor: .human, at: t1)
        #expect(try store.undo() == .setIntent("New intent"))
        #expect(store.document?.overview.intent == "Initial intent")
        #expect(try store.redo() == .setIntent("New intent"))
        #expect(store.document?.overview.intent == "New intent")

        // Steps: add, update, status, move, blocker link/unlink, archive, archiveDoneSteps, delete
        let s1 = try store.apply(.addStep(title: "First"), actor: .human, at: t1)
        let s2 = try store.apply(.addStep(title: "Second"), actor: .human, at: t1)
        let s3 = try store.apply(.addStep(title: "Third"), actor: .human, at: t1)
        #expect(s1.createdID == "1")
        #expect(s2.createdID == "2")
        #expect(s3.createdID == "3")
        #expect(store.document?.activeSteps.map(\.id) == ["1", "2", "3"])

        // Add before an existing step (order stays separate from ID)
        let s4 = try store.apply(.addStep(id: "19f", title: "Inserted", position: .before("2")), actor: .human, at: t1)
        #expect(s4.createdID == "19f")
        #expect(store.document?.activeSteps.map(\.id) == ["1", "19f", "2", "3"])

        // Move steps (.first, .last, .before, .after, .index)
        try store.apply(.moveStep(id: "3", position: .first), actor: .human, at: t1)
        #expect(store.document?.activeSteps.map(\.id) == ["3", "1", "19f", "2"])
        #expect(try store.undo() == .moveStep(id: "3", position: .first))
        #expect(store.document?.activeSteps.map(\.id) == ["1", "19f", "2", "3"])

        try store.apply(.moveStep(id: "1", position: .after("2")), actor: .human, at: t1)
        #expect(store.document?.activeSteps.map(\.id) == ["19f", "2", "1", "3"])

        try store.apply(.moveStep(id: "3", position: .before("19f")), actor: .human, at: t1)
        #expect(store.document?.activeSteps.map(\.id) == ["3", "19f", "2", "1"])

        try store.apply(.moveStep(id: "3", position: .last), actor: .human, at: t1)
        #expect(store.document?.activeSteps.map(\.id) == ["19f", "2", "1", "3"])

        try store.apply(.moveStep(id: "3", position: .index(1)), actor: .human, at: t1)
        #expect(store.document?.activeSteps.map(\.id) == ["19f", "3", "2", "1"])

        // Update fields & status
        try store.apply(.updateStep(id: "19f", title: "Plan Store", instruction: "Write store", completionCheck: "Tests green", notes: "No md", priority: .low, blockerNote: "None yet"), actor: .human, at: t1)
        try store.apply(.setStepStatus(id: "19f", status: .blocked), actor: .human, at: t1)
        #expect(store.document?.step(id: "19f")?.status == .blocked)
        #expect(store.document?.step(id: "19f")?.priority == .low)

        // Blocker linking, cycle rejection, unlinking
        try store.apply(.linkStepBlocker(stepID: "2", blockerStepID: "1"), actor: .human, at: t1)
        try store.apply(.linkStepBlocker(stepID: "3", blockerStepID: "2"), actor: .human, at: t1)
        #expect(throws: PlanStoreError.circularBlocker(stepID: "1", blockerStepID: "3")) {
            try store.apply(.linkStepBlocker(stepID: "1", blockerStepID: "3"), actor: .human, at: t1)
        }
        #expect(throws: PlanStoreError.invalidBlocker(stepID: "1", blockerStepID: "1", reason: "a step cannot block itself")) {
            try store.apply(.linkStepBlocker(stepID: "1", blockerStepID: "1"), actor: .human, at: t1)
        }
        try store.apply(.unlinkStepBlocker(stepID: "3", blockerStepID: "2"), actor: .human, at: t1)
        #expect(store.document?.step(id: "3")?.blockerStepIDs.isEmpty == true)

        // Linked Docs, Decisions, Open Questions, Log Entries + link/unlink/archive/delete + undo
        let docID = try #require(try store.apply(.addDoc(path: "DESIGN.md", title: "Design", note: "Core spec"), actor: .human, at: t1).createdID)
        try store.apply(.linkDocToStep(docID: docID, stepID: "1"), actor: .human, at: t1)
        try store.apply(.updateDoc(id: docID, title: .clear, note: "Updated note"), actor: .human, at: t1)
        #expect(store.document?.doc(id: docID)?.title == nil)
        #expect(store.document?.doc(id: docID)?.displayTitle == "DESIGN.md")

        let decID = try #require(try store.apply(.addDecision(title: "Use JSON", status: .proposed, date: "2026-11-29"), actor: .human, at: t1).createdID)
        try store.apply(.updateDecision(id: decID, body: "One file per item", status: .decided, date: .set("2026-11-30")), actor: .human, at: t1)
        try store.apply(.linkDecisionToStep(decisionID: decID, stepID: "1"), actor: .human, at: t1)

        let qID = try #require(try store.apply(.addOpenQuestion(question: "Worktree commit mode?"), actor: .human, at: t1).createdID)
        try store.apply(.updateOpenQuestion(id: qID, notes: "Check 19i"), actor: .human, at: t1)
        try store.apply(.linkOpenQuestionToStep(questionID: qID, stepID: "1"), actor: .human, at: t1)

        let logID = try #require(try store.apply(.addLogEntry(title: "Started", date: "2026-11-29", body: "Initial pass"), actor: .human, at: t1).createdID)
        try store.apply(.updateLogEntry(id: logID, body: "Updated body"), actor: .human, at: t1)
        try store.apply(.linkLogEntryToStep(entryID: logID, stepID: "1"), actor: .human, at: t1)

        // Cross-reference lookups for step "1"
        #expect(store.document?.docs(forStep: "1").map(\.id) == [docID])
        #expect(store.document?.decisions(forStep: "1").map(\.id) == [decID])
        #expect(store.document?.openQuestions(forStep: "1").map(\.id) == [qID])
        #expect(store.document?.logEntries(forStep: "1").map(\.id) == [logID])
        #expect(store.document?.blockedSteps(byStep: "1").map(\.id) == ["2"])
        #expect(store.document?.blockingSteps(forStep: "2").map(\.id) == ["1"])

        // Deleting step "1" removes its file AND cleans up references in step 2, doc, decision, question, log;
        // undoing deleteStep restores the file and every single reference!
        try store.apply(.deleteStep(id: "1"), actor: .human, at: t1)
        #expect(store.document?.step(id: "1") == nil)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL(for: .step("1")).path))
        #expect(store.document?.step(id: "2")?.blockerStepIDs.isEmpty == true)
        #expect(store.document?.doc(id: docID)?.stepIDs.isEmpty == true)
        #expect(store.document?.decision(id: decID)?.stepIDs.isEmpty == true)
        #expect(store.document?.openQuestion(id: qID)?.stepIDs.isEmpty == true)
        #expect(store.document?.logEntry(id: logID)?.stepIDs.isEmpty == true)

        #expect(try store.undo() == .deleteStep(id: "1"))
        #expect(store.document?.step(id: "1") != nil)
        #expect(FileManager.default.fileExists(atPath: store.fileURL(for: .step("1")).path))
        #expect(store.document?.step(id: "2")?.blockerStepIDs == ["1"])
        #expect(store.document?.doc(id: docID)?.stepIDs == ["1"])
        #expect(store.document?.decision(id: decID)?.stepIDs == ["1"])
        #expect(store.document?.openQuestion(id: qID)?.stepIDs == ["1"])
        #expect(store.document?.logEntry(id: logID)?.stepIDs == ["1"])

        // Unlink & archive operations
        try store.apply(.unlinkDocFromStep(docID: docID, stepID: "1"), actor: .human, at: t1)
        try store.apply(.unlinkDecisionFromStep(decisionID: decID, stepID: "1"), actor: .human, at: t1)
        try store.apply(.unlinkOpenQuestionFromStep(questionID: qID, stepID: "1"), actor: .human, at: t1)
        try store.apply(.unlinkLogEntryFromStep(entryID: logID, stepID: "1"), actor: .human, at: t1)
        #expect(store.document?.docs(forStep: "1").isEmpty == true)

        try store.apply(.setStepStatus(id: "1", status: .done), actor: .human, at: t1)
        try store.apply(.setStepStatus(id: "2", status: .done), actor: .human, at: t1)
        try store.apply(.archiveDoneSteps, actor: .human, at: t1)
        #expect(store.document?.archivedSteps.map(\.id).sorted() == ["1", "2"])
        #expect(try store.undo() == .archiveDoneSteps)
        #expect(store.document?.archivedSteps.isEmpty == true)

        try store.apply(.setDocArchived(id: docID, archived: true), actor: .human, at: t1)
        try store.apply(.setDecisionArchived(id: decID, archived: true), actor: .human, at: t1)
        try store.apply(.setOpenQuestionArchived(id: qID, archived: true), actor: .human, at: t1)
        try store.apply(.setLogEntryArchived(id: logID, archived: true), actor: .human, at: t1)
        #expect(store.document?.archivedDocs.map(\.id) == [docID])
        #expect(store.document?.archivedDecisions.map(\.id) == [decID])
        #expect(store.document?.archivedOpenQuestions.map(\.id) == [qID])
        #expect(store.document?.archivedLogEntries.map(\.id) == [logID])

        // Delete non-step items and undo restores their files
        try store.apply(.deleteDoc(id: docID), actor: .human, at: t1)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL(for: .doc(docID)).path))
        _ = try store.undo()
        #expect(FileManager.default.fileExists(atPath: store.fileURL(for: .doc(docID)).path))

        try store.apply(.deleteDecision(id: decID), actor: .human, at: t1)
        try store.apply(.deleteOpenQuestion(id: qID), actor: .human, at: t1)
        try store.apply(.deleteLogEntry(id: logID), actor: .human, at: t1)
        #expect(store.document?.decisions.isEmpty == true)
        #expect(store.document?.openQuestions.isEmpty == true)
        #expect(store.document?.logEntries.isEmpty == true)

        // Disk matches memory after entire sequence
        #expect(try PlanStore.load(from: store.planDirectory) == store.document)
    }

    @Test func groupingNextStepAndDelegationPrompt() throws {
        let workspace = try scratch()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let store = PlanStore(workspace: workspace)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        try store.createPlan(goal: "Ship 19f", actor: .human, at: t0)
        try store.apply(.setCurrentState(summary: "19c done.", next: "Finish 19f."), actor: .human, at: t0)

        try store.apply(.addStep(id: "1", title: "Done step", status: .done), actor: .human, at: t0)
        try store.apply(.addStep(id: "2", title: "Blocked step", status: .blocked), actor: .human, at: t0)
        try store.apply(.addStep(id: "3", title: "Started step", instruction: "Build PlanStore.", completionCheck: "All tests pass.", notes: "No compat.", status: .started), actor: .human, at: t0)
        try store.apply(.addStep(id: "4", title: "Next normal", status: .todo, priority: .normal), actor: .human, at: t0)
        try store.apply(.addStep(id: "5", title: "Low prio", status: .todo, priority: .low), actor: .human, at: t0)
        try store.apply(.addStep(id: "6", title: "Future idea", status: .todo, priority: .future), actor: .human, at: t0)
        try store.apply(.addStep(id: "7", title: "Deferred item", status: .deferred, priority: .normal), actor: .human, at: t0)

        try store.apply(.addDoc(id: "design", path: "DESIGN.md", note: "UI layout", stepIDs: ["3"]), actor: .human, at: t0)
        try store.apply(.addDoc(id: "unrelated", path: "README.md", stepIDs: ["4"]), actor: .human, at: t0)
        try store.apply(.addDecision(id: "d1", title: "JSON store", body: "One file per item", stepIDs: ["3"]), actor: .human, at: t0)
        try store.apply(.addDecision(id: "d2", title: "Other decision", stepIDs: ["4"]), actor: .human, at: t0)

        let doc = try #require(store.document)
        #expect(doc.steps(in: .now).map(\.id) == ["2", "3"])
        #expect(doc.steps(in: .next).map(\.id) == ["4"])
        #expect(doc.steps(in: .later).map(\.id) == ["5", "6", "7"])
        #expect(doc.steps(in: .done).map(\.id) == ["1"])
        #expect(doc.nextStep?.id == "3") // started wins over todo/blocked

        // Start in Chat delegates with just the step ID and title; full details are served via stepDetailText / plan_get_step
        let prompt = try #require(doc.delegationPrompt(forStepID: "3"))
        #expect(prompt == "Work on step 3: Started step")

        let detail = try #require(doc.stepDetailText(forStepID: "3"))
        #expect(detail.contains("Step 3: Started step"))
        #expect(detail.contains("Build PlanStore."))
        #expect(detail.contains("All tests pass."))
        #expect(detail.contains("No compat."))
        #expect(detail.contains("19c done."))
        #expect(detail.contains("JSON store"))
        #expect(detail.contains("DESIGN.md"))
        #expect(!detail.contains("README.md"))
        #expect(!detail.contains("Other decision"))
    }

    @Test func worktreeResolvesToMainCheckoutPlan() async throws {
        let root = try scratch("pre-plan-wt")
        defer { try? FileManager.default.removeItem(at: root) }

        let mainRepo = root.appending(path: "repo", directoryHint: .isDirectory)
        let linkedWT = root.appending(path: "repo-feature", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: mainRepo, withIntermediateDirectories: true)

        #expect(await git(["init", "-b", "main"], in: mainRepo).outcome.isSuccess)
        try Data("hello\n".utf8).write(to: mainRepo.appending(path: "README.md"))
        #expect(await git(["add", "README.md"], in: mainRepo).outcome.isSuccess)
        #expect(await git(["commit", "-m", "initial"], in: mainRepo).outcome.isSuccess)
        #expect(await git(["worktree", "add", "-b", "feature/plan", linkedWT.path], in: mainRepo).outcome.isSuccess)

        let resolvedMain = PlanLocation.mainCheckout(for: mainRepo)
        let resolvedFromWT = PlanLocation.mainCheckout(for: linkedWT)
        #expect(resolvedFromWT.resolvingSymlinksInPath().path == resolvedMain.resolvingSymlinksInPath().path)

        let mainStore = PlanStore(workspace: mainRepo)
        let wtStore = PlanStore(workspace: linkedWT)
        #expect(wtStore.planDirectory.resolvingSymlinksInPath().path == mainStore.planDirectory.resolvingSymlinksInPath().path)

        // Create plan from the main checkout, read & mutate from the linked worktree, reload in main.
        try mainStore.createPlan(goal: "Shared repo plan", actor: .human)
        #expect(try wtStore.reload() == true)
        #expect(wtStore.document?.overview.goal == "Shared repo plan")

        try wtStore.apply(.addStep(id: "19f", title: "Built from worktree"), actor: .agent("claude"))
        #expect(try mainStore.reload() == true)
        #expect(mainStore.document?.step(id: "19f")?.title == "Built from worktree")
        #expect(mainStore.document?.step(id: "19f")?.updatedBy == .agent("claude"))
    }

    @Test func validationRejectsBadIDsDuplicateIDsBadPathsAndUnsupportedSchema() throws {
        let workspace = try scratch()
        defer { try? FileManager.default.removeItem(at: workspace) }

        #expect(throws: PlanStoreError.invalidID("")) { _ = try PlanLocation.validateID("") }
        #expect(throws: PlanStoreError.invalidID(".hidden")) { _ = try PlanLocation.validateID(".hidden") }
        #expect(throws: PlanStoreError.invalidID("a/b")) { _ = try PlanLocation.validateID("a/b") }
        #expect(throws: PlanStoreError.invalidID("has space")) { _ = try PlanLocation.validateID("has space") }
        #expect(try PlanLocation.validateID("19c") == "19c")

        #expect(throws: PlanStoreError.invalidDocPath("/etc/passwd")) { _ = try PlanLocation.normalizedDocPath("/etc/passwd") }
        #expect(throws: PlanStoreError.invalidDocPath("../outside.md")) { _ = try PlanLocation.normalizedDocPath("../outside.md") }
        #expect(throws: PlanStoreError.invalidDocPath("   ")) { _ = try PlanLocation.normalizedDocPath("   ") }
        #expect(try PlanLocation.normalizedDocPath("./docs/DESIGN.md") == "docs/DESIGN.md")

        let store = PlanStore(workspace: workspace)
        try store.createPlan(goal: "Validation", actor: .human)
        try store.apply(.addStep(id: "19c", title: "One"), actor: .human)
        // Case-insensitive duplicate check prevents APFS filename collision
        #expect(throws: PlanStoreError.duplicateID("19C")) {
            try store.apply(.addStep(id: "19C", title: "Duplicate"), actor: .human)
        }

        // Schema version check rejects unsupported versions (zero backward compatibility)
        let badOverview = """
        {"schemaVersion":99,"goal":"Future","intent":"","updatedAt":"2026-11-29T22:00:00.000Z","updatedBy":"human"}
        """
        try Data(badOverview.utf8).write(to: store.fileURL(for: .overview))
        #expect(throws: PlanStoreError.unsupportedSchemaVersion(found: 99, expected: PlanStore.schemaVersion, file: "plan.json")) {
            _ = try PlanStore.load(from: store.planDirectory)
        }

        // Corrupt JSON throws typed error
        try Data("not valid json".utf8).write(to: store.fileURL(for: .overview))
        do {
            _ = try PlanStore.load(from: store.planDirectory)
            Issue.record("Expected corruptFile error")
        } catch let error as PlanStoreError {
            if case .corruptFile(let path, _) = error {
                #expect(path == "plan.json")
            } else {
                Issue.record("Unexpected PlanStoreError: \(error)")
            }
        }
    }

    @Test func planOperationRoundTripsThroughJSON() throws {
        let ops: [PlanOperation] = [
            .setGoal("Ship Pre"),
            .addStep(id: "19h", title: "MCP access", instruction: "Bundle pre-mcp", status: .todo, priority: .normal, blockerStepIDs: ["19g"]),
            .moveStep(id: "19h", position: .before("19i")),
            .updateDoc(id: "design", title: .clear, note: "Spec"),
            .addDecision(title: "Local default", status: .decided, date: "2026-11-29", stepIDs: ["19f"]),
            .addLogEntry(title: "Done 19f", date: "2026-11-29", stepIDs: ["19f"], body: "All green."),
        ]
        let data = try PlanJSON.makeEncoder().encode(ops)
        let decoded = try PlanJSON.makeDecoder().decode([PlanOperation].self, from: data)
        #expect(decoded == ops)
    }

    @Test func folderWatcherDetectsExternalCreateEditAndDelete() async throws {
        let workspace = try scratch("pre-plan-watch")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let planDir = PlanLocation.defaultPlanDirectory(for: workspace)
        // Deterministic affects() filter checks
        #expect(PlanFolderWatcher.affects(planDirectory: planDir, events: [DiskEvent(url: planDir.appending(path: "steps/1.json"))]))
        #expect(PlanFolderWatcher.affects(planDirectory: planDir, events: [DiskEvent(url: planDir)]))
        #expect(!PlanFolderWatcher.affects(planDirectory: planDir, events: [DiskEvent(url: workspace.appending(path: "README.md"))]))
        #expect(PlanFolderWatcher.affects(planDirectory: planDir, events: [DiskEvent(url: workspace.appending(path: ".pre"), isRenamed: true)]))

        // Live FSEvents check: start watching BEFORE `.pre/plan/` exists
        let store = PlanStore(workspace: workspace)
        let counter = ChangeCounter()
        let watcher = await MainActor.run {
            PlanFolderWatcher(planDirectory: planDir, latency: 0.05) {
                counter.count += 1
            }
        }
        #expect(watcher != nil)
        defer { watcher?.stop() }

        try await Task.sleep(for: .milliseconds(250))

        // External writer creates the plan
        let external = PlanStore(workspace: workspace)
        try external.createPlan(goal: "Created externally", actor: .agent("claude"))
        try await waitFor { await MainActor.run { counter.count >= 1 } }
        #expect(try store.reload() == true)
        #expect(store.document?.overview.goal == "Created externally")

        // Local edit pushes onto undo stack; then an external edit invalidates undo on reload
        try store.apply(.setGoal("Local edit"), actor: .human)
        #expect(store.canUndo)
        #expect(try store.reload() == false) // own write preserves undo
        #expect(store.canUndo)

        await MainActor.run { counter.count = 0 }
        try external.reload()
        try external.apply(.addStep(id: "1", title: "External step"), actor: .agent("codex"))
        try await waitFor { await MainActor.run { counter.count >= 1 } }
        #expect(try store.reload() == true)
        #expect(store.document?.step(id: "1")?.title == "External step")
        #expect(!store.canUndo) // cleared after external change

        // External deletion
        await MainActor.run { counter.count = 0 }
        try external.deletePlan()
        try await waitFor { await MainActor.run { counter.count >= 1 } }
        #expect(try store.reload() == true)
        #expect(store.document == nil)
    }


    @Test func repeatedInsertionsBetweenStepsRebalanceCleanlyAndUndo() throws {
        let workspace = try scratch()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let store = PlanStore(workspace: workspace)
        try store.createPlan(goal: "Rebalance", actor: .human)
        try store.apply(.addStep(id: "a", title: "A"), actor: .human)
        try store.apply(.addStep(id: "b", title: "B"), actor: .human)

        // Repeatedly insert before "b" until the midpoint gap collapses and triggers rebalancing.
        for i in 1...30 {
            try store.apply(.addStep(id: "m\(i)", title: "Mid \(i)", position: .before("b")), actor: .human)
        }
        let ids = try #require(store.document?.activeSteps.map(\.id))
        #expect(ids.first == "a")
        #expect(ids.last == "b")
        #expect(ids.count == 32)
        #expect(try PlanStore.load(from: store.planDirectory) == store.document)

        // Undo the last insertion and verify disk still matches memory.
        _ = try store.undo()
        #expect(store.document?.activeSteps.count == 31)
        #expect(try PlanStore.load(from: store.planDirectory) == store.document)
    }

    // MARK: - Step 19i: Plan Folder Setting, Discovery, Worktrees, and Move

    @Test func planFolderValidationAndResolutionPrecedence() throws {
        let workspace = try scratch("pre-plan-resolve")
        defer { try? FileManager.default.removeItem(at: workspace) }

        // Default local resolution
        let local = try PlanLocation.resolve(for: workspace)
        #expect(!local.isCommitted)
        #expect(local.source == .defaultLocal)
        #expect(local.relativePath == ".pre/plan")
        #expect(local.directory == PlanLocation.defaultPlanDirectory(for: workspace))

        // Invalid / reserved plan folders are rejected
        for bad in ["../escape", "/abs/path", ".", "./", ".git", ".git/plan", ".pre", ".pre/plan-local", ".pre/plan-local/x", ".pre/chats"] {
            #expect(throws: PlanStoreError.invalidPlanFolder(bad)) {
                _ = try PlanLocation.normalizePlanFolder(bad)
            }
        }
        #expect(try PlanLocation.normalizePlanFolder("  ") == nil)
        #expect(try PlanLocation.normalizePlanFolder("./docs//plan/") == "docs/plan")
        #expect(try PlanLocation.normalizePlanFolder(".pre/plan/") == ".pre/plan")

        // Global default applies when no workspace setting or discovered committed folder exists
        let globalDefault = try PlanLocation.resolve(for: workspace, defaultFolder: "docs/plan")
        #expect(globalDefault.isCommitted)
        #expect(globalDefault.source == .setting)
        #expect(globalDefault.relativePath == "docs/plan")

        // Standard committed folder discovery (docs/plan/plan.json) beats global default
        let docsPlan = PlanStore(planDirectory: workspace.appending(path: "docs/plan", directoryHint: .isDirectory))
        try docsPlan.createPlan(goal: "Committed in docs/plan")
        let discovered = try PlanLocation.resolve(for: workspace, defaultFolder: "other/plan")
        #expect(discovered.isCommitted)
        #expect(discovered.source == .standardFolder)
        #expect(discovered.relativePath == "docs/plan")

        // Committed .pre-plan pointer file beats standard folders
        try PlanLocation.writePointerFile(folder: "specs/roadmap", in: workspace)
        let viaPointer = try PlanLocation.resolve(for: workspace)
        #expect(viaPointer.isCommitted)
        #expect(viaPointer.source == .pointerFile)
        #expect(viaPointer.relativePath == "specs/roadmap")

        // Explicit workspace .pre/settings.json plan.folder beats .pre-plan and standard folders
        try SettingsFile.update(
            key: SettingKey.planFolder.rawValue,
            value: .string(".pre/plan"),
            in: SettingsFile.workspaceURL(mainFolder: workspace),
            kind: .workspace,
            createPreFolder: workspace
        )
        let explicitWorkspace = try PlanLocation.resolve(for: workspace)
        #expect(!explicitWorkspace.isCommitted)
        #expect(explicitWorkspace.source == .setting)
        #expect(explicitWorkspace.relativePath == ".pre/plan")
    }

    @Test func movePlanBothWaysPreservesLocalStateAndSyncsPointer() throws {
        let workspace = try scratch("pre-plan-move")
        defer { try? FileManager.default.removeItem(at: workspace) }

        // Create local plan + local-only state (proposal + chat archive)
        let store = try PlanStore.open(workspace: workspace)
        try store.createPlan(goal: "Movable plan", intent: "Keep local state in .pre/")
        try store.apply(.addStep(id: "1", title: "Step one"))
        try store.apply(.addDoc(path: "README.md", title: "Readme"))
        let originalDoc = try #require(store.document)

        let proposal = try PlanProposal.make(
            operations: [.setStepStatus(id: "1", status: .done)],
            summary: "Finish 1",
            chatID: "chat:1",
            agent: "claude",
            document: originalDoc
        )
        try PlanProposalStore(workspace: workspace).save(proposal)
        let chatDir = PreFolder.url(main: workspace).appending(path: "chats", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: chatDir, withIntermediateDirectories: true)
        let chatMarker = chatDir.appending(path: "1.json")
        try Data("{}".utf8).write(to: chatMarker)

        // 1. Move local .pre/plan -> standard committed docs/plan
        let localLoc = try PlanLocation.resolve(for: workspace)
        let toStandard = try PlanStore.movePlan(workspace: workspace, from: localLoc, toRelativePath: "docs/plan")
        #expect(toStandard.movedFiles)
        #expect(toStandard.to.isCommitted)
        #expect(toStandard.to.relativePath == "docs/plan")
        #expect(!toStandard.wrotePointerFile)
        #expect(!FileManager.default.fileExists(atPath: PlanLocation.pointerFileURL(for: workspace).path))
        #expect(!FileManager.default.fileExists(atPath: localLoc.directory.path))
        #expect(try PlanStore.load(from: toStandard.to.directory) == originalDoc)
        // Local-only state stays untouched in .pre/
        #expect(PlanProposalStore(workspace: workspace, planLocation: toStandard.to).loadAll().count == 1)
        #expect(FileManager.default.fileExists(atPath: chatMarker.path))

        // Overlapping destination or non-empty destination is refused
        #expect(throws: PlanStoreError.moveConflict("The destination folder cannot be inside or contain the current plan folder.")) {
            _ = try PlanStore.movePlan(workspace: workspace, from: toStandard.to, toRelativePath: "docs/plan/nested")
        }
        let existingConflict = workspace.appending(path: "other/plan", directoryHint: .isDirectory)
        try PlanStore(planDirectory: existingConflict).createPlan(goal: "Other")
        #expect(throws: PlanStoreError.destinationAlreadyHasPlan("other/plan")) {
            _ = try PlanStore.movePlan(workspace: workspace, from: toStandard.to, toRelativePath: "other/plan")
        }

        // 2. Move standard committed docs/plan -> custom committed specs/roadmap (writes .pre-plan)
        let toCustom = try PlanStore.movePlan(workspace: workspace, from: toStandard.to, toRelativePath: "specs/roadmap")
        #expect(toCustom.movedFiles)
        #expect(toCustom.wrotePointerFile)
        #expect(try PlanLocation.readPointerFile(in: workspace) == "specs/roadmap")
        #expect(!FileManager.default.fileExists(atPath: toStandard.to.directory.path))
        #expect(try PlanStore.load(from: toCustom.to.directory) == originalDoc)

        // 3. Move custom committed specs/roadmap -> back to local .pre/plan (removes .pre-plan)
        let backLocal = try PlanStore.movePlan(workspace: workspace, from: toCustom.to, toRelativePath: ".pre/plan")
        #expect(backLocal.movedFiles)
        #expect(!backLocal.to.isCommitted)
        #expect(backLocal.removedPointerFile)
        #expect(!FileManager.default.fileExists(atPath: PlanLocation.pointerFileURL(for: workspace).path))
        #expect(!FileManager.default.fileExists(atPath: toCustom.to.directory.path))
        #expect(try PlanStore.load(from: backLocal.to.directory) == originalDoc)
        #expect(PlanProposalStore(workspace: workspace, planLocation: backLocal.to).loadAll().count == 1)
    }

    @Test func committedPlanFollowsWorktreeBranchAndFreshCloneDiscoversWithoutSettings() async throws {
        let root = try scratch("pre-plan-git-19i")
        defer { try? FileManager.default.removeItem(at: root) }

        let repo = root.appending(path: "repo", directoryHint: .isDirectory)
        let worktree = root.appending(path: "wt-feature", directoryHint: .isDirectory)
        let clone = root.appending(path: "clone", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

        #expect(await git(["init", "-b", "main"], in: repo).outcome.isSuccess)
        try Data("# Repo\n".utf8).write(to: repo.appending(path: "README.md"))

        // Create local plan, move to committed docs/plan, commit on main
        let initialStore = try PlanStore.open(workspace: repo)
        try initialStore.createPlan(goal: "Main Goal")
        try initialStore.apply(.addStep(id: "1", title: "Main step"))
        let move = try PlanStore.movePlan(
            workspace: repo,
            from: try #require(initialStore.location),
            toRelativePath: "docs/plan"
        )
        #expect(move.to.relativePath == "docs/plan")
        #expect(await git(["add", "README.md", "docs/plan"], in: repo).outcome.isSuccess)
        #expect(await git(["commit", "-m", "Add committed plan"], in: repo).outcome.isSuccess)

        // Fresh clone has no .pre/settings.json, yet discovers docs/plan automatically
        #expect(await git(["clone", repo.path, clone.path], in: root).outcome.isSuccess)
        #expect(!FileManager.default.fileExists(atPath: PreFolder.url(main: clone).path))
        let cloneLoc = try PlanLocation.resolve(for: clone)
        #expect(cloneLoc.isCommitted)
        #expect(cloneLoc.source == .standardFolder)
        #expect(cloneLoc.relativePath == "docs/plan")
        let cloneStore = try PlanStore.open(workspace: clone)
        try cloneStore.reload()
        #expect(cloneStore.document?.overview.goal == "Main Goal")
        #expect(cloneStore.document?.step(id: "1")?.title == "Main step")

        // Linked worktree on a separate branch gets its OWN branch's committed plan and proposals
        #expect(await git(["worktree", "add", "-b", "feature", worktree.path], in: repo).outcome.isSuccess)
        let wtLoc = try PlanLocation.resolve(for: worktree)
        #expect(wtLoc.isCommitted)
        #expect(wtLoc.directory == FileNode.canonical(worktree.appending(path: "docs/plan", directoryHint: .isDirectory)))
        #expect(wtLoc.directory != move.to.directory)
        #expect(PlanLocation.proposalsDirectory(for: worktree, planLocation: wtLoc)
                != PlanLocation.proposalsDirectory(for: repo, planLocation: move.to))

        let wtStore = try PlanStore.open(workspace: worktree)
        try wtStore.reload()
        try wtStore.apply(.addStep(id: "2", title: "Feature-only step"))
        // Main checkout's committed plan is unchanged
        let mainStore = try PlanStore.open(workspace: repo)
        try mainStore.reload()
        #expect(mainStore.document?.step(id: "2") == nil)
        #expect(wtStore.document?.step(id: "2")?.title == "Feature-only step")

        // Custom committed folder (.pre-plan pointer) also works in a fresh clone
        let clone2 = root.appending(path: "clone-custom", directoryHint: .isDirectory)
        _ = try PlanStore.movePlan(workspace: repo, from: move.to, toRelativePath: "specs/roadmap")
        #expect(await git(["add", "-A"], in: repo).outcome.isSuccess)
        #expect(await git(["commit", "-m", "Move plan to custom folder"], in: repo).outcome.isSuccess)
        #expect(await git(["clone", repo.path, clone2.path], in: root).outcome.isSuccess)
        let clone2Loc = try PlanLocation.resolve(for: clone2)
        #expect(clone2Loc.isCommitted)
        #expect(clone2Loc.source == .pointerFile)
        #expect(clone2Loc.relativePath == "specs/roadmap")
        let clone2Store = try PlanStore.open(workspace: clone2)
        try clone2Store.reload()
        #expect(clone2Store.document?.overview.goal == "Main Goal")
    }

    @Test func deletePlanPreservesUnrelatedFilesInSharedFolder() throws {
        let workspace = try scratch("pre-plan-delete-shared")
        defer { try? FileManager.default.removeItem(at: workspace) }

        // Pre-existing docs/ folder with an unrelated user file
        let docsDir = workspace.appending(path: "docs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
        let guide = docsDir.appending(path: "guide.md")
        try Data("# User Guide\n".utf8).write(to: guide)

        // Create local plan, add a step, move it into existing docs/
        let store = try PlanStore.open(workspace: workspace)
        try store.createPlan(goal: "Shared folder plan")
        try store.apply(.addStep(id: "1", title: "Step one"))
        let moved = try PlanStore.movePlan(
            workspace: workspace,
            from: try #require(store.location),
            toRelativePath: "docs"
        )
        #expect(moved.wrotePointerFile)
        #expect(FileManager.default.fileExists(atPath: docsDir.appending(path: "plan.json").path))
        #expect(FileManager.default.fileExists(atPath: guide.path))

        // Delete plan: plan files & .pre-plan are removed, but docs/ and guide.md stay intact
        let movedStore = try PlanStore.open(workspace: workspace)
        try movedStore.reload()
        try movedStore.deletePlan()
        #expect(!FileManager.default.fileExists(atPath: docsDir.appending(path: "plan.json").path))
        #expect(!FileManager.default.fileExists(atPath: docsDir.appending(path: "current-state.json").path))
        #expect(!FileManager.default.fileExists(atPath: docsDir.appending(path: "steps").path))
        #expect(!FileManager.default.fileExists(atPath: PlanLocation.pointerFileURL(for: workspace).path))
        #expect(FileManager.default.fileExists(atPath: guide.path))
        #expect(try String(contentsOf: guide, encoding: .utf8) == "# User Guide\n")
    }

    @Test func movePlanInLinkedWorktreeCarriesProposalsAcrossLocalAndCommitted() async throws {
        let root = try scratch("pre-plan-wt-proposals")
        defer { try? FileManager.default.removeItem(at: root) }

        let repo = root.appending(path: "repo", directoryHint: .isDirectory)
        let worktree = root.appending(path: "wt", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        #expect(await git(["init", "-b", "main"], in: repo).outcome.isSuccess)
        try Data("# Repo\n".utf8).write(to: repo.appending(path: "README.md"))
        #expect(await git(["add", "README.md"], in: repo).outcome.isSuccess)
        #expect(await git(["commit", "-m", "Init"], in: repo).outcome.isSuccess)
        #expect(await git(["worktree", "add", "-b", "feature", worktree.path], in: repo).outcome.isSuccess)

        // Open shared local plan in the linked worktree and leave a pending proposal
        let wtStore = try PlanStore.open(workspace: worktree)
        try wtStore.createPlan(goal: "Worktree Plan")
        try wtStore.apply(.addStep(id: "1", title: "Step one"))
        let localLoc = try #require(wtStore.location)
        #expect(!localLoc.isCommitted)
        let doc = try #require(wtStore.document)
        let proposal = try PlanProposal.make(
            operations: [.setStepStatus(id: "1", status: .done)],
            summary: "Mark done",
            chatID: "chat:1",
            agent: "claude",
            document: doc
        )
        let localProposalStore = PlanProposalStore(workspace: worktree, planLocation: localLoc)
        try localProposalStore.save(proposal)
        #expect(localProposalStore.loadAll().map(\.id) == [proposal.id])

        // Move plan to committed docs/plan from the linked worktree: proposal moves to worktree proposals dir
        let toCommitted = try PlanStore.movePlan(workspace: worktree, from: localLoc, toRelativePath: "docs/plan")
        let committedProposalStore = PlanProposalStore(workspace: worktree, planLocation: toCommitted.to)
        #expect(committedProposalStore.directory != localProposalStore.directory)
        #expect(committedProposalStore.loadAll().map(\.id) == [proposal.id])
        #expect(localProposalStore.loadAll().isEmpty)

        // Move plan back to local .pre/plan: proposal moves back to main checkout proposals dir
        let backLocal = try PlanStore.movePlan(workspace: worktree, from: toCommitted.to, toRelativePath: ".pre/plan")
        let restoredLocalStore = PlanProposalStore(workspace: worktree, planLocation: backLocal.to)
        #expect(restoredLocalStore.loadAll().map(\.id) == [proposal.id])
        #expect(committedProposalStore.loadAll().isEmpty)
    }

    @Test func branchSwitchFollowsCommittedPlanLocationWithoutWorkspaceOverride() async throws {
        let root = try scratch("pre-plan-branch-switch")
        defer { try? FileManager.default.removeItem(at: root) }

        let repo = root.appending(path: "repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        #expect(await git(["init", "-b", "main"], in: repo).outcome.isSuccess)
        try Data("# Repo\n".utf8).write(to: repo.appending(path: "README.md"))

        // Branch main has committed plan in docs/plan
        let store = try PlanStore.open(workspace: repo)
        try store.createPlan(goal: "Main Docs Plan")
        let toDocs = try PlanStore.movePlan(workspace: repo, from: try #require(store.location), toRelativePath: "docs/plan")
        #expect(await git(["add", "-A"], in: repo).outcome.isSuccess)
        #expect(await git(["commit", "-m", "Add docs/plan"], in: repo).outcome.isSuccess)

        // Branch feature moves plan to planning/ (writes .pre-plan) and commits
        #expect(await git(["checkout", "-b", "feature"], in: repo).outcome.isSuccess)
        _ = try PlanStore.movePlan(workspace: repo, from: toDocs.to, toRelativePath: "planning")
        #expect(await git(["add", "-A"], in: repo).outcome.isSuccess)
        #expect(await git(["commit", "-m", "Move plan to planning"], in: repo).outcome.isSuccess)
        let featLoc = try PlanLocation.resolve(for: repo)
        #expect(featLoc.relativePath == "planning")
        #expect(featLoc.source == .pointerFile)

        // Switching back to main resolves back to docs/plan automatically
        #expect(await git(["checkout", "main"], in: repo).outcome.isSuccess)
        let mainLoc = try PlanLocation.resolve(for: repo)
        #expect(mainLoc.relativePath == "docs/plan")
        #expect(mainLoc.source == .standardFolder)
        let reloaded = try PlanStore.open(workspace: repo)
        try reloaded.reload()
        #expect(reloaded.document?.overview.goal == "Main Docs Plan")
    }

    @MainActor final class ChangeCounter { var count = 0 }

    private func waitFor(_ condition: () async -> Bool) async throws {
        for _ in 0..<80 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("Timed out waiting for PlanFolderWatcher event")
    }
}
