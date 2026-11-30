import EditorCore
import Foundation
import Testing

@Suite("Plan pane grouping, ordering, and commands")
struct PlanPaneTests {
    private func makeWorkspace() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "pre-plan-pane-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func stepGroupingFollowsNowNextLaterDoneRules() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let store = PlanStore(workspace: workspace)
        try store.createPlan(goal: "Ship Pre")
        try store.apply(.addStep(id: "1", title: "Active work", status: .started))
        try store.apply(.addStep(id: "2", title: "Blocked work", status: .blocked))
        try store.apply(.addStep(id: "3", title: "Normal todo", status: .todo, priority: .normal))
        try store.apply(.addStep(id: "4", title: "Low todo", status: .todo, priority: .low))
        try store.apply(.addStep(id: "5", title: "Future todo", status: .todo, priority: .future))
        try store.apply(.addStep(id: "6", title: "Deferred work", status: .deferred, priority: .normal))
        try store.apply(.addStep(id: "7", title: "Finished work", status: .done))
        try store.apply(.addStep(id: "8", title: "Archived done", status: .done))
        try store.apply(.setStepArchived(id: "8", archived: true))

        let doc = try #require(store.document)
        #expect(doc.steps(in: .now).map(\.id) == ["1", "2"])
        #expect(doc.steps(in: .next).map(\.id) == ["3"])
        #expect(doc.steps(in: .later).map(\.id) == ["4", "5", "6"])
        #expect(doc.steps(in: .done).map(\.id) == ["7"])
    }

    @Test func dragReorderWithinAndAcrossGroupsIsAtomicAndUndoable() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let store = PlanStore(workspace: workspace)
        try store.createPlan(goal: "Reorder test")
        try store.apply(.addStep(id: "1", title: "First"))
        try store.apply(.addStep(id: "2", title: "Second"))
        try store.apply(.addStep(id: "3", title: "Third"))

        var doc = try #require(store.document)
        #expect(doc.steps(in: .next).map(\.id) == ["1", "2", "3"])

        // No-op when dropping on self or already right before target.
        #expect(PlanStepOrdering.moveOperations(moving: "1", toGroup: .next, before: "1", in: doc).isEmpty)
        #expect(PlanStepOrdering.moveOperations(moving: "1", toGroup: .next, before: "2", in: doc).isEmpty)
        #expect(PlanStepOrdering.moveOperations(moving: "3", toGroup: .next, before: nil, in: doc).isEmpty)

        // Drag "3" before "1" within Next.
        let withinOps = PlanStepOrdering.moveOperations(moving: "3", toGroup: .next, before: "1", in: doc)
        #expect(withinOps == [.moveStep(id: "3", position: .before("1"))])
        try store.apply(withinOps, label: "Move Step")
        doc = try #require(store.document)
        #expect(doc.steps(in: .next).map(\.id) == ["3", "1", "2"])

        // Drag "2" across groups from Next into Now (status becomes started).
        let toNowOps = PlanStepOrdering.moveOperations(moving: "2", toGroup: .now, before: nil, in: doc)
        try store.apply(toNowOps, label: "Move Step")
        doc = try #require(store.document)
        #expect(doc.steps(in: .now).map(\.id) == ["2"])
        #expect(doc.step(id: "2")?.status == .started)
        #expect(doc.steps(in: .next).map(\.id) == ["3", "1"])

        // Drag "2" from Now into Later (status todo + priority low) as one atomic undo step.
        let toLaterOps = PlanStepOrdering.moveOperations(moving: "2", toGroup: .later, before: nil, in: doc)
        #expect(toLaterOps.count >= 2)
        try store.apply(toLaterOps, label: "Move Step")
        doc = try #require(store.document)
        #expect(doc.steps(in: .later).map(\.id) == ["2"])
        #expect(doc.step(id: "2")?.status == .todo)
        #expect(doc.step(id: "2")?.priority == .low)
        #expect(store.undoActionTitle == "Move Step")

        // One single undo restores "2" back to Now (started) with normal priority.
        try store.undo()
        doc = try #require(store.document)
        #expect(doc.steps(in: .now).map(\.id) == ["2"])
        #expect(doc.step(id: "2")?.status == .started)
        #expect(doc.step(id: "2")?.priority == .normal)
        #expect(store.redoActionTitle == "Move Step")

        // Drag from Later back to Next resets priority to normal.
        try store.redo()
        doc = try #require(store.document)
        let backToNext = PlanStepOrdering.moveOperations(moving: "2", toGroup: .next, before: "1", in: doc)
        try store.apply(backToNext, label: "Move Step")
        doc = try #require(store.document)
        #expect(doc.steps(in: .next).map(\.id) == ["3", "2", "1"])
        #expect(doc.step(id: "2")?.priority == .normal)
    }

    @Test func moveUpDownRespectsGroupBoundaries() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let store = PlanStore(workspace: workspace)
        try store.createPlan(goal: "Move up/down")
        try store.apply(.addStep(id: "1", title: "A"))
        try store.apply(.addStep(id: "2", title: "B"))
        try store.apply(.addStep(id: "3", title: "C", status: .started))

        var doc = try #require(store.document)
        #expect(PlanStepOrdering.moveUpOperation(stepID: "1", in: doc) == nil)
        #expect(PlanStepOrdering.moveDownOperation(stepID: "2", in: doc) == nil)
        #expect(PlanStepOrdering.moveUpOperation(stepID: "3", in: doc) == nil)
        #expect(PlanStepOrdering.moveDownOperation(stepID: "3", in: doc) == nil)

        let upOp = try #require(PlanStepOrdering.moveUpOperation(stepID: "2", in: doc))
        try store.apply(upOp)
        doc = try #require(store.document)
        #expect(doc.steps(in: .next).map(\.id) == ["2", "1"])

        let downOp = try #require(PlanStepOrdering.moveDownOperation(stepID: "2", in: doc))
        try store.apply(downOp)
        doc = try #require(store.document)
        #expect(doc.steps(in: .next).map(\.id) == ["1", "2"])
    }

    @Test func suggestedIDsSlugsAndEligibleBlockersPreventCycles() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let store = PlanStore(workspace: workspace)
        try store.createPlan(goal: "IDs and Blockers")
        try store.apply(.addStep(id: "5b", title: "Step 5b"))
        try store.apply(.addStep(id: "19f", title: "Step 19f"))
        try store.apply(.addStep(id: "20", title: "Step 20"))

        var doc = try #require(store.document)
        #expect(PlanStepOrdering.nextSuggestedStepID(in: doc) == "21")

        // Slug generation is unique case-insensitively and valid.
        let firstSlug = PlanStepOrdering.slugID(from: "DESIGN.md", prefix: "doc", existing: [])
        #expect(firstSlug == "doc-design-md")
        let secondSlug = PlanStepOrdering.slugID(from: "DESIGN.md", prefix: "doc", existing: ["DOC-DESIGN-MD"])
        #expect(secondSlug == "doc-design-md-2")

        // 20 blocked by 19f, 19f blocked by 5b → 5b cannot be blocked by 20 or 19f (cycle).
        try store.apply(.linkStepBlocker(stepID: "20", blockerStepID: "19f"))
        try store.apply(.linkStepBlocker(stepID: "19f", blockerStepID: "5b"))
        doc = try #require(store.document)

        #expect(PlanStepOrdering.eligibleBlockers(forStep: "5b", in: doc).isEmpty)
        #expect(PlanStepOrdering.eligibleBlockers(forStep: "19f", in: doc).isEmpty)
        #expect(PlanStepOrdering.eligibleBlockers(forStep: "20", in: doc).map(\.id) == ["5b"])
    }

    @Test func commandAvailabilityMatchesWindowAndSelectionState() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }

        // 1. No folder open: no Plan commands available.
        let noFolder = PlanCommandContext(hasMainFolder: false, document: nil, selectedStepID: nil)
        #expect(!noFolder.allows(.showPlan))
        #expect(!noFolder.allows(.newPlan))
        #expect(!noFolder.allows(.draftPlanWithAgent))
        #expect(!noFolder.allows(.addPlanStep))

        // 2. Folder open without plan: Show Plan, New Plan, Draft with Agent available.
        let empty = PlanCommandContext(hasMainFolder: true, document: nil, selectedStepID: nil)
        #expect(empty.allows(.showPlan))
        #expect(empty.allows(.newPlan))
        #expect(empty.allows(.draftPlanWithAgent))
        #expect(!empty.allows(.addPlanStep))
        #expect(!empty.allows(.deletePlan))
        #expect(!empty.allows(.archiveDonePlanSteps))

        // 3. Active plan with steps: New Plan disabled; Add/Docs/Decisions/Log enabled.
        let store = PlanStore(workspace: workspace)
        try store.createPlan(goal: "Commands test")
        try store.apply(.addStep(id: "1", title: "Step 1", status: .todo))
        try store.apply(.addStep(id: "2", title: "Step 2", status: .done))
        try store.apply(.addStep(id: "3", title: "Step 3", status: .todo))
        let doc = try #require(store.document)

        let selectedTodo = PlanCommandContext(hasMainFolder: true, document: doc, selectedStepID: "1")
        #expect(!selectedTodo.allows(.newPlan))
        #expect(selectedTodo.allows(.addPlanStep))
        #expect(selectedTodo.allows(.addPlanDoc))
        #expect(selectedTodo.allows(.addPlanDecision))
        #expect(selectedTodo.allows(.addPlanQuestion))
        #expect(selectedTodo.allows(.addPlanLogEntry))
        #expect(selectedTodo.allows(.revisePlanInChat))
        #expect(selectedTodo.allows(.deletePlan))
        #expect(selectedTodo.allows(.archiveDonePlanSteps))
        #expect(selectedTodo.allows(.deletePlanStep))
        #expect(!selectedTodo.allows(.movePlanStepUp))
        #expect(selectedTodo.allows(.movePlanStepDown))
        #expect(!selectedTodo.allows(.markPlanStepTodo))
        #expect(selectedTodo.allows(.markPlanStepStarted))
        #expect(selectedTodo.allows(.markPlanStepBlocked))
        #expect(selectedTodo.allows(.markPlanStepDone))
        #expect(selectedTodo.allows(.markPlanStepDeferred))
        #expect(selectedTodo.allows(.startPlanStepInChat))

        // 4. Selected done step cannot start in chat or be marked done again.
        let selectedDone = PlanCommandContext(hasMainFolder: true, document: doc, selectedStepID: "2")
        #expect(!selectedDone.allows(.markPlanStepDone))
        #expect(selectedDone.allows(.markPlanStepTodo))
        #expect(!selectedDone.allows(.startPlanStepInChat))

        // 5. KeyScope.plan, defaultPlanDirectory canonical match, and SmartEntry.plan(for:) integration.
        #expect(PlanLocation.defaultPlanDirectory(for: workspace) == store.planDirectory)
        #expect(KeyContext.paneScope(for: .plan) == .plan)
        #expect(SmartEntry.plan(for: nil).isPersistent)
        #expect(SmartEntry.plan(for: nil).detail == nil)
        #expect(SmartEntry.plan(for: doc).detail == "Next: Step 1")
    }

    @Test func inPlaceDragListGeometryIsMonotonicAndMapsCrossGroupDrops() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let store = PlanStore(workspace: workspace)
        try store.createPlan(goal: "In-place sort")
        try store.apply(.addStep(id: "1", title: "First"))
        try store.apply(.addStep(id: "2", title: "Second"))
        let doc = try #require(store.document)

        // [Now(0), Next(1), Step 1(2), Step 2(3), Later(4), Done(5)]
        let items = PlanStepOrdering.flatListItems(in: doc)
        #expect(items == [
            .groupHeader(.now),
            .groupHeader(.next),
            .step(id: "1", group: .next),
            .step(id: "2", group: .next),
            .groupHeader(.later),
            .groupHeader(.done),
        ])

        let minYs: [Double]   = [0,  25, 60, 100, 140, 175]
        let heights: [Double] = [25, 35, 40,  40,  35,  35]
        let source = 2 // Step 1 (center 80)

        // Resting center maps back to source index with zero displacement.
        #expect(PlanStepOrdering.dragTargetIndex(draggedCenterY: 80, sourceIndex: source, itemMinYs: minYs, itemHeights: heights) == 2)
        for i in 0..<items.count {
            #expect(PlanStepOrdering.dragDisplacement(forIndex: i, sourceIndex: source, targetIndex: 2, draggedHeight: 40) == 0)
        }

        // Target index is monotonically non-decreasing across the full vertical sweep.
        var previous = 1
        for y in stride(from: 0.0, through: 220.0, by: 2.0) {
            let target = PlanStepOrdering.dragTargetIndex(draggedCenterY: y, sourceIndex: source, itemMinYs: minYs, itemHeights: heights)
            #expect(target >= previous)
            #expect(target >= 1 && target < items.count)
            previous = target
        }

        // Up into empty Now (target 1): Next slides down +40, slot starts at 25.
        #expect(PlanStepOrdering.dragTargetIndex(draggedCenterY: 50, sourceIndex: source, itemMinYs: minYs, itemHeights: heights) == 1)
        #expect(PlanStepOrdering.dragDisplacement(forIndex: 1, sourceIndex: source, targetIndex: 1, draggedHeight: 40) == 40)
        #expect(PlanStepOrdering.settledTopY(sourceIndex: source, targetIndex: 1, itemMinYs: minYs, itemHeights: heights) == 25)
        let toNow = try #require(PlanStepOrdering.dropTarget(movingIndex: source, toIndex: 1, in: items))
        #expect(toNow.group == .now && toNow.beforeStepID == nil)

        // Down past Step 2 (target 3, end of Next): Step 2 slides up -40, slot starts at 100.
        #expect(PlanStepOrdering.dragTargetIndex(draggedCenterY: 110, sourceIndex: source, itemMinYs: minYs, itemHeights: heights) == 3)
        #expect(PlanStepOrdering.dragDisplacement(forIndex: 3, sourceIndex: source, targetIndex: 3, draggedHeight: 40) == -40)
        #expect(PlanStepOrdering.settledTopY(sourceIndex: source, targetIndex: 3, itemMinYs: minYs, itemHeights: heights) == 100)
        let toNextEnd = try #require(PlanStepOrdering.dropTarget(movingIndex: source, toIndex: 3, in: items))
        #expect(toNextEnd.group == .next && toNextEnd.beforeStepID == nil)

        // Down into empty Later (target 4) and Done (target 5).
        #expect(PlanStepOrdering.dragTargetIndex(draggedCenterY: 145, sourceIndex: source, itemMinYs: minYs, itemHeights: heights) == 4)
        let toLater = try #require(PlanStepOrdering.dropTarget(movingIndex: source, toIndex: 4, in: items))
        #expect(toLater.group == .later && toLater.beforeStepID == nil)

        #expect(PlanStepOrdering.dragTargetIndex(draggedCenterY: 185, sourceIndex: source, itemMinYs: minYs, itemHeights: heights) == 5)
        let toDone = try #require(PlanStepOrdering.dropTarget(movingIndex: source, toIndex: 5, in: items))
        #expect(toDone.group == .done && toDone.beforeStepID == nil)
    }
}
