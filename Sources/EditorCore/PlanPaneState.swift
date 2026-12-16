import Foundation

/// Top-level sections in the Plan pane (PLAN step 19g).
public enum PlanPaneSection: String, CaseIterable, Identifiable, Sendable {
    case steps
    case docs
    case decisions
    case log
    case archive

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .steps: return "Steps"
        case .docs: return "Docs"
        case .decisions: return "Decisions"
        case .log: return "Log"
        case .archive: return "Archive"
        }
    }

    public var symbolName: String {
        switch self {
        case .steps: return "checklist"
        case .docs: return "doc.text"
        case .decisions: return "signpost.right"
        case .log: return "clock.arrow.circlepath"
        case .archive: return "archivebox"
        }
    }
}

/// Flat display item in the Plan pane's grouped step list (group headers + steps),
/// keeping every step under one stable identity for smooth cross-group drag sorting.
public enum PlanStepListItem: Equatable, Identifiable, Sendable {
    case groupHeader(PlanDocument.StepGroup)
    case step(id: String, group: PlanDocument.StepGroup)

    public var id: String {
        switch self {
        case .groupHeader(let group): return "group:\(group.rawValue)"
        case .step(let id, _): return "step:\(id)"
        }
    }
}

/// Pure ordering, grouping, ID generation, and blocker helpers for the Plan pane.
public enum PlanStepOrdering {
    /// Flat list of all four group headers and their active steps in display order.
    public static func flatListItems(in document: PlanDocument) -> [PlanStepListItem] {
        var result: [PlanStepListItem] = []
        for group in PlanDocument.StepGroup.allCases {
            result.append(.groupHeader(group))
            for step in document.steps(in: group) {
                result.append(.step(id: step.id, group: group))
            }
        }
        return result
    }

    /// Computes the live target index (`1 ..< itemMinYs.count`) for an item dragged from
    /// `sourceIndex` whose visual center is `draggedCenterY`. Thresholds depend only on the
    /// frozen drag-start geometry and are strictly monotonic, so holding at any Y never oscillates.
    public static func dragTargetIndex(
        draggedCenterY: Double,
        sourceIndex: Int,
        itemMinYs: [Double],
        itemHeights: [Double]
    ) -> Int {
        let count = itemMinYs.count
        guard count > 1, count == itemHeights.count,
              sourceIndex >= 1, sourceIndex < count else {
            return max(1, min(sourceIndex, max(1, count - 1)))
        }
        let draggedHeight = itemHeights[sourceIndex]
        var target = 1
        for index in 1..<count where index != sourceIndex {
            let collapsedMinY = index < sourceIndex ? itemMinYs[index] : (itemMinYs[index] - draggedHeight)
            let threshold = collapsedMinY + (itemHeights[index] + draggedHeight) / 2.0
            if draggedCenterY >= threshold {
                target += 1
            }
        }
        return min(target, count - 1)
    }

    /// Vertical displacement applied to a non-dragged item at `index` while `sourceIndex`
    /// is previewed at `targetIndex`.
    public static func dragDisplacement(
        forIndex index: Int,
        sourceIndex: Int,
        targetIndex: Int,
        draggedHeight: Double
    ) -> Double {
        if targetIndex > sourceIndex, index > sourceIndex, index <= targetIndex {
            return -draggedHeight
        }
        if targetIndex < sourceIndex, index >= targetIndex, index < sourceIndex {
            return draggedHeight
        }
        return 0
    }

    /// Top Y of the open slot at `targetIndex` in the frozen drag-start coordinate space.
    public static func settledTopY(
        sourceIndex: Int,
        targetIndex: Int,
        itemMinYs: [Double],
        itemHeights: [Double]
    ) -> Double {
        guard sourceIndex >= 0, sourceIndex < itemMinYs.count,
              targetIndex >= 0, targetIndex < itemMinYs.count,
              itemMinYs.count == itemHeights.count else {
            return 0
        }
        let draggedHeight = itemHeights[sourceIndex]
        if targetIndex == sourceIndex {
            return itemMinYs[sourceIndex]
        }
        if targetIndex < sourceIndex {
            return itemMinYs[targetIndex]
        }
        return itemMinYs[targetIndex] + itemHeights[targetIndex] - draggedHeight
    }

    /// Converts moving the step at `sourceIndex` to `targetIndex` in `items` into the
    /// `(targetGroup, beforeStepID)` pair accepted by `moveOperations(moving:toGroup:before:in:)`.
    public static func dropTarget(
        movingIndex sourceIndex: Int,
        toIndex targetIndex: Int,
        in items: [PlanStepListItem]
    ) -> (group: PlanDocument.StepGroup, beforeStepID: String?)? {
        guard sourceIndex >= 1, sourceIndex < items.count,
              targetIndex >= 1, targetIndex < items.count else { return nil }
        guard case .step = items[sourceIndex] else { return nil }

        var reordered = items
        let moved = reordered.remove(at: sourceIndex)
        reordered.insert(moved, at: targetIndex)

        var targetGroup: PlanDocument.StepGroup?
        for idx in stride(from: targetIndex - 1, through: 0, by: -1) {
            if case .groupHeader(let group) = reordered[idx] {
                targetGroup = group
                break
            }
        }
        guard let group = targetGroup else { return nil }

        let beforeStepID: String?
        if targetIndex + 1 < reordered.count, case .step(let nextID, _) = reordered[targetIndex + 1] {
            beforeStepID = nextID
        } else {
            beforeStepID = nil
        }
        return (group, beforeStepID)
    }
    /// Computes the typed operations required to drop `stepID` into `targetGroup` before
    /// `targetStepID` (or at the end of `targetGroup` when `targetStepID` is `nil`).
    /// Returns an empty array when the drop is a no-op.
    public static func moveOperations(
        moving stepID: String,
        toGroup targetGroup: PlanDocument.StepGroup,
        before targetStepID: String?,
        in document: PlanDocument
    ) -> [PlanOperation] {
        guard let step = document.step(id: stepID), !step.archived else { return [] }
        if let targetStepID, targetStepID == stepID { return [] }

        var operations: [PlanOperation] = []
        let currentGroup = PlanDocument.group(for: step)

        // 1. Adjust status / priority when dragging across groups so the step belongs to targetGroup.
        if currentGroup != targetGroup {
            switch targetGroup {
            case .now:
                if step.status != .started && step.status != .blocked {
                    operations.append(.setStepStatus(id: stepID, status: .started))
                }
            case .next:
                if step.status != .todo {
                    operations.append(.setStepStatus(id: stepID, status: .todo))
                }
                if step.priority != .normal {
                    operations.append(.updateStep(id: stepID, priority: .normal))
                }
            case .later:
                if step.status == .deferred {
                    break
                }
                if step.status != .todo {
                    operations.append(.setStepStatus(id: stepID, status: .todo))
                }
                if step.priority == .normal {
                    operations.append(.updateStep(id: stepID, priority: .low))
                }
            case .done:
                if step.status != .done {
                    operations.append(.setStepStatus(id: stepID, status: .done))
                }
            }
        }

        // 2. Compute the target order position within `targetGroup`.
        let groupSteps = document.steps(in: targetGroup)
        if let targetStepID, groupSteps.contains(where: { $0.id == targetStepID }) {
            // Skip move if already immediately before targetStepID within the same group.
            if currentGroup == targetGroup,
               let fromIndex = groupSteps.firstIndex(where: { $0.id == stepID }),
               let targetIndex = groupSteps.firstIndex(where: { $0.id == targetStepID }),
               fromIndex + 1 == targetIndex {
                return operations
            }
            operations.append(.moveStep(id: stepID, position: .before(targetStepID)))
        } else {
            let others = groupSteps.filter { $0.id != stepID }
            if let last = others.last {
                // Skip move if already the last step in the same group.
                if currentGroup == targetGroup, groupSteps.last?.id == stepID {
                    return operations
                }
                operations.append(.moveStep(id: stepID, position: .after(last.id)))
            } else if currentGroup != targetGroup {
                // Target group was empty; place at the end of active steps.
                operations.append(.moveStep(id: stepID, position: .last))
            }
        }

        return operations
    }

    /// Moves `stepID` up one slot within its current `StepGroup`, or `nil` if already first.
    public static func moveUpOperation(stepID: String, in document: PlanDocument) -> PlanOperation? {
        guard let step = document.step(id: stepID), !step.archived else { return nil }
        let group = document.steps(in: PlanDocument.group(for: step))
        guard let index = group.firstIndex(where: { $0.id == stepID }), index > 0 else { return nil }
        return .moveStep(id: stepID, position: .before(group[index - 1].id))
    }

    /// Moves `stepID` down one slot within its current `StepGroup`, or `nil` if already last.
    public static func moveDownOperation(stepID: String, in document: PlanDocument) -> PlanOperation? {
        guard let step = document.step(id: stepID), !step.archived else { return nil }
        let group = document.steps(in: PlanDocument.group(for: step))
        guard let index = group.firstIndex(where: { $0.id == stepID }), index + 1 < group.count else { return nil }
        return .moveStep(id: stepID, position: .after(group[index + 1].id))
    }

    /// Next clean numeric step ID (max leading integer + 1), guaranteed unique case-insensitively.
    public static func nextSuggestedStepID(in document: PlanDocument) -> String {
        let existing = Set(document.steps.map { $0.id.lowercased() })
        var maxNumber = 0
        for step in document.steps {
            let digits = step.id.prefix { $0.isNumber }
            if let value = Int(digits), value > maxNumber {
                maxNumber = value
            }
        }
        var candidate = maxNumber + 1
        while existing.contains("\(candidate)") {
            candidate += 1
        }
        return "\(candidate)"
    }

    /// Builds a valid, case-insensitively unique item ID from free text (e.g. a doc path or title).
    public static func slugID(from text: String, prefix: String, existing: [String]) -> String {
        let used = Set(existing.map { $0.lowercased() })
        let slug = text.lowercased().map { char -> Character in
            (char.isASCII && (char.isLetter || char.isNumber)) ? char : "-"
        }
        var collapsed = ""
        var prevDash = false
        for char in slug {
            if char == "-" {
                if !prevDash && !collapsed.isEmpty { collapsed.append("-") }
                prevDash = true
            } else {
                collapsed.append(char)
                prevDash = false
            }
        }
        while collapsed.hasSuffix("-") { collapsed.removeLast() }
        if collapsed.count > 36 {
            collapsed = String(collapsed.prefix(36))
            while collapsed.hasSuffix("-") { collapsed.removeLast() }
        }
        let base: String
        if collapsed.isEmpty {
            base = prefix
        } else if prefix.isEmpty {
            base = collapsed
        } else {
            base = "\(prefix)-\(collapsed)"
        }
        if !used.contains(base.lowercased()), (try? PlanLocation.validateID(base)) != nil {
            return base
        }
        var suffix = 2
        while true {
            let candidate = "\(base)-\(suffix)"
            if !used.contains(candidate.lowercased()), (try? PlanLocation.validateID(candidate)) != nil {
                return candidate
            }
            suffix += 1
        }
    }

    /// Active steps that can legally be added as a blocker of `stepID` without creating a cycle
    /// or duplicating an existing blocker.
    public static func eligibleBlockers(forStep stepID: String, in document: PlanDocument) -> [PlanStep] {
        guard let step = document.step(id: stepID) else { return [] }
        let alreadyLinked = Set(step.blockerStepIDs)
        return document.activeSteps.filter { candidate in
            guard candidate.id != stepID, !alreadyLinked.contains(candidate.id) else { return false }
            return !wouldCreateCycle(stepID: stepID, addingBlocker: candidate.id, in: document)
        }
    }

    private static func wouldCreateCycle(stepID: String, addingBlocker blockerID: String, in document: PlanDocument) -> Bool {
        var visited: Set<String> = [blockerID]
        var queue: [String] = [blockerID]
        while let current = queue.popLast() {
            if current == stepID { return true }
            guard let item = document.step(id: current) else { continue }
            for next in item.blockerStepIDs where visited.insert(next).inserted {
                queue.append(next)
            }
        }
        return false
    }
}

/// Command availability context for Plan commands in menus, keybindings, and unified input (⌘L).
public struct PlanCommandContext: Equatable, Sendable {
    public var hasMainFolder: Bool
    public var hasPlan: Bool
    public var selectedStepID: String?
    public var selectedStepStatus: PlanStep.Status?
    public var hasDoneSteps: Bool
    public var canMoveSelectedStepUp: Bool
    public var canMoveSelectedStepDown: Bool

    public init(
        hasMainFolder: Bool,
        document: PlanDocument?,
        selectedStepID: String?
    ) {
        self.hasMainFolder = hasMainFolder
        self.hasPlan = document != nil
        if let document, let selectedStepID, let step = document.step(id: selectedStepID), !step.archived {
            self.selectedStepID = step.id
            self.selectedStepStatus = step.status
            self.canMoveSelectedStepUp = PlanStepOrdering.moveUpOperation(stepID: step.id, in: document) != nil
            self.canMoveSelectedStepDown = PlanStepOrdering.moveDownOperation(stepID: step.id, in: document) != nil
        } else {
            self.selectedStepID = nil
            self.selectedStepStatus = nil
            self.canMoveSelectedStepUp = false
            self.canMoveSelectedStepDown = false
        }
        self.hasDoneSteps = document?.steps(in: .done).isEmpty == false
    }

    public func allows(_ command: EditorCommand) -> Bool {
        switch command {
        case .showPlan, .draftPlanWithAgent:
            return hasMainFolder
        case .newPlan:
            return hasMainFolder && !hasPlan
        case .addPlanStep, .addPlanDoc, .addPlanDecision, .addPlanQuestion, .addPlanLogEntry,
             .revisePlanInChat, .movePlanFolder, .archivePlan, .deletePlan:
            return hasMainFolder && hasPlan
        case .deletePlanStep:
            return hasPlan && selectedStepID != nil
        case .movePlanStepUp:
            return hasPlan && canMoveSelectedStepUp
        case .movePlanStepDown:
            return hasPlan && canMoveSelectedStepDown
        case .markPlanStepTodo:
            return selectedStepStatus != nil && selectedStepStatus != .todo
        case .markPlanStepStarted:
            return selectedStepStatus != nil && selectedStepStatus != .started
        case .markPlanStepBlocked:
            return selectedStepStatus != nil && selectedStepStatus != .blocked
        case .markPlanStepDone:
            return selectedStepStatus != nil && selectedStepStatus != .done
        case .markPlanStepDeferred:
            return selectedStepStatus != nil && selectedStepStatus != .deferred
        case .startPlanStepInChat:
            return selectedStepID != nil && selectedStepStatus != .done
        case .archiveDonePlanSteps:
            return hasPlan && hasDoneSteps
        default:
            return false
        }
    }
}

public extension PlanOperation {
    /// Short menu-ready description for Edit › Undo / Redo (e.g. "Undo Add Step").
    var actionTitle: String {
        switch self {
        case .setGoal: return "Edit Plan Goal"
        case .setIntent: return "Edit Plan Intent"
        case .setCurrentState: return "Edit Current State"
        case .addStep: return "Add Step"
        case .updateStep: return "Edit Step"
        case .setStepStatus(_, let status): return "Mark Step \(status.displayName)"
        case .moveStep: return "Reorder Step"
        case .linkStepBlocker: return "Add Blocker"
        case .unlinkStepBlocker: return "Remove Blocker"
        case .setStepArchived(_, let archived): return archived ? "Archive Step" : "Restore Step"
        case .archiveDoneSteps: return "Archive Done Steps"
        case .deleteStep: return "Delete Step"
        case .addDoc: return "Link Doc"
        case .updateDoc: return "Edit Doc"
        case .linkDocToStep: return "Link Doc to Step"
        case .unlinkDocFromStep: return "Unlink Doc from Step"
        case .setDocArchived(_, let archived): return archived ? "Archive Doc" : "Restore Doc"
        case .deleteDoc: return "Delete Doc"
        case .addDecision: return "Add Decision"
        case .updateDecision: return "Edit Decision"
        case .linkDecisionToStep: return "Link Decision to Step"
        case .unlinkDecisionFromStep: return "Unlink Decision from Step"
        case .setDecisionArchived(_, let archived): return archived ? "Archive Decision" : "Restore Decision"
        case .deleteDecision: return "Delete Decision"
        case .addOpenQuestion: return "Add Open Question"
        case .updateOpenQuestion: return "Edit Open Question"
        case .linkOpenQuestionToStep: return "Link Question to Step"
        case .unlinkOpenQuestionFromStep: return "Unlink Question from Step"
        case .setOpenQuestionArchived(_, let archived): return archived ? "Archive Question" : "Restore Question"
        case .deleteOpenQuestion: return "Delete Question"
        case .addLogEntry: return "Add Log Entry"
        case .updateLogEntry: return "Edit Log Entry"
        case .linkLogEntryToStep: return "Link Log Entry to Step"
        case .unlinkLogEntryFromStep: return "Unlink Log Entry from Step"
        case .setLogEntryArchived(_, let archived): return archived ? "Archive Log Entry" : "Restore Log Entry"
        case .deleteLogEntry: return "Delete Log Entry"
        }
    }
}
