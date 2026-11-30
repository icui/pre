import Foundation

/// Distinguishes "leave optional field untouched" (`nil` at the operation parameter) from
/// "set value" (`.set`) or "clear to nil" (`.clear`).
public enum PlanOptionalPatch<Value: Equatable & Codable & Sendable>: Equatable, Codable, Sendable {
    case set(Value)
    case clear
}

/// Target position when moving a step within the active step order.
public enum PlanStepPosition: Equatable, Hashable, Codable, Sendable {
    case first
    case last
    case before(String)
    case after(String)
    case index(Int)
}

/// Identifies a single JSON file in the plan store.
public enum PlanItemKey: Equatable, Hashable, Codable, Sendable {
    case overview
    case currentState
    case step(String)
    case doc(String)
    case decision(String)
    case openQuestion(String)
    case logEntry(String)

    /// Relative path inside the plan directory.
    public var relativePath: String {
        switch self {
        case .overview:
            return "plan.json"
        case .currentState:
            return "current-state.json"
        case let .step(id):
            return "steps/\(id).json"
        case let .doc(id):
            return "docs/\(id).json"
        case let .decision(id):
            return "decisions/\(id).json"
        case let .openQuestion(id):
            return "questions/\(id).json"
        case let .logEntry(id):
            return "log/\(id).json"
        }
    }
}

/// Errors returned by `PlanOperationEngine` and `PlanStore`.
public enum PlanStoreError: Error, LocalizedError, Equatable, Sendable {
    case noPlan
    case planAlreadyExists
    case invalidID(String)
    case duplicateID(String)
    case itemNotFound(PlanItemKey)
    case invalidDocPath(String)
    case invalidBlocker(stepID: String, blockerStepID: String, reason: String)
    case circularBlocker(stepID: String, blockerStepID: String)
    case unsupportedSchemaVersion(found: Int, expected: Int, file: String)
    case corruptFile(path: String, detail: String)
    case invalidPlanFolder(String)
    case destinationAlreadyHasPlan(String)
    case moveConflict(String)

    public var errorDescription: String? {
        switch self {
        case .noPlan:
            return "No project plan exists in this workspace."
        case .planAlreadyExists:
            return "A project plan already exists in this folder."
        case let .invalidID(id):
            return "Invalid plan item ID “\(id)”. Use letters, digits, dots, underscores, or hyphens without a leading dot."
        case let .duplicateID(id):
            return "A plan item with ID “\(id)” already exists."
        case let .itemNotFound(key):
            return "Plan item not found: \(key.relativePath)."
        case let .invalidDocPath(path):
            return "Invalid linked doc path “\(path)”. Use a workspace-relative path without “..”."
        case let .invalidBlocker(stepID, blockerStepID, reason):
            return "Cannot link step \(blockerStepID) as a blocker of \(stepID): \(reason)."
        case let .circularBlocker(stepID, blockerStepID):
            return "Linking step \(blockerStepID) as a blocker of \(stepID) would create a cycle."
        case let .unsupportedSchemaVersion(found, expected, file):
            return "Unsupported plan schema version \(found) in \(file) (expected \(expected))."
        case let .corruptFile(path, detail):
            return "Could not read plan file \(path): \(detail)."
        case let .invalidPlanFolder(folder):
            return "Invalid plan folder “\(folder)”. Use a workspace-relative folder path that does not point to .pre, .pre/plan-local, or .git."
        case let .destinationAlreadyHasPlan(path):
            return "“\(path)” already contains plan files. Choose an empty or different folder."
        case let .moveConflict(reason):
            return "Could not move plan: \(reason)"
        }
    }
}

/// Typed mutations applied to a `PlanDocument` (from the Plan pane, in-process AFM3, or `pre-mcp`).
public enum PlanOperation: Equatable, Codable, Sendable {
    // Overview (`plan.json`)
    case setGoal(String)
    case setIntent(String)

    // Current state (`current-state.json`)
    case setCurrentState(summary: String? = nil, next: String? = nil, needsHumanCheck: [String]? = nil)

    // Steps (`steps/<id>.json`)
    case addStep(
        id: String? = nil,
        title: String,
        instruction: String = "",
        completionCheck: String = "",
        notes: String = "",
        status: PlanStep.Status = .todo,
        priority: PlanStep.Priority = .normal,
        blockerStepIDs: [String] = [],
        blockerNote: String = "",
        beforeStepID: String? = nil
    )
    case updateStep(
        id: String,
        title: String? = nil,
        instruction: String? = nil,
        completionCheck: String? = nil,
        notes: String? = nil,
        priority: PlanStep.Priority? = nil,
        blockerNote: String? = nil
    )
    case setStepStatus(id: String, status: PlanStep.Status)
    case moveStep(id: String, position: PlanStepPosition)
    case linkStepBlocker(stepID: String, blockerStepID: String)
    case unlinkStepBlocker(stepID: String, blockerStepID: String)
    case setStepArchived(id: String, archived: Bool)
    case deleteStep(id: String)
    case archiveDoneSteps

    // Linked Docs (`docs/<id>.json`)
    case addDoc(
        id: String? = nil,
        path: String,
        title: String? = nil,
        note: String = "",
        stepIDs: [String] = []
    )
    case updateDoc(
        id: String,
        path: String? = nil,
        title: PlanOptionalPatch<String>? = nil,
        note: String? = nil,
        stepIDs: [String]? = nil
    )
    case linkDocToStep(docID: String, stepID: String)
    case unlinkDocFromStep(docID: String, stepID: String)
    case setDocArchived(id: String, archived: Bool)
    case deleteDoc(id: String)

    // Decisions (`decisions/<id>.json`)
    case addDecision(
        id: String? = nil,
        title: String,
        body: String = "",
        status: PlanDecision.Status = .decided,
        date: String? = nil,
        stepIDs: [String] = []
    )
    case updateDecision(
        id: String,
        title: String? = nil,
        body: String? = nil,
        status: PlanDecision.Status? = nil,
        date: PlanOptionalPatch<String>? = nil,
        stepIDs: [String]? = nil
    )
    case linkDecisionToStep(decisionID: String, stepID: String)
    case unlinkDecisionFromStep(decisionID: String, stepID: String)
    case setDecisionArchived(id: String, archived: Bool)
    case deleteDecision(id: String)

    // Open Questions (`questions/<id>.json`)
    case addOpenQuestion(
        id: String? = nil,
        question: String,
        notes: String = "",
        stepIDs: [String] = []
    )
    case updateOpenQuestion(
        id: String,
        question: String? = nil,
        notes: String? = nil,
        stepIDs: [String]? = nil
    )
    case linkOpenQuestionToStep(questionID: String, stepID: String)
    case unlinkOpenQuestionFromStep(questionID: String, stepID: String)
    case setOpenQuestionArchived(id: String, archived: Bool)
    case deleteOpenQuestion(id: String)

    // Handoff Log (`log/<id>.json`)
    case addLogEntry(
        id: String? = nil,
        title: String,
        date: String? = nil,
        stepIDs: [String] = [],
        body: String = ""
    )
    case updateLogEntry(
        id: String,
        title: String? = nil,
        date: PlanOptionalPatch<String>? = nil,
        stepIDs: [String]? = nil,
        body: String? = nil
    )
    case linkLogEntryToStep(entryID: String, stepID: String)
    case unlinkLogEntryFromStep(entryID: String, stepID: String)
    case setLogEntryArchived(id: String, archived: Bool)
    case deleteLogEntry(id: String)
}

/// The result of applying one `PlanOperation` to a `PlanDocument`.
public struct PlanMutation: Equatable, Sendable {
    public var document: PlanDocument
    public var touchedItems: Set<PlanItemKey>
    public var createdID: String?

    public var didChange: Bool { !touchedItems.isEmpty }

    public init(document: PlanDocument, touchedItems: Set<PlanItemKey>, createdID: String? = nil) {
        self.document = document
        self.touchedItems = touchedItems
        self.createdID = createdID
    }
}

/// Pure reducer applying typed `PlanOperation` values to a `PlanDocument`, stamping
/// `updatedAt` and `updatedBy` on touched items and returning the exact set of modified files.
public enum PlanOperationEngine {
    public static func apply(
        _ operation: PlanOperation,
        to original: PlanDocument,
        actor: PlanActor,
        at rawNow: Date
    ) throws -> PlanMutation {
        let now = PlanJSON.normalizeDate(rawNow)
        var doc = original
        var touched: Set<PlanItemKey> = []
        var createdID: String?

        switch operation {
        case let .setGoal(goal):
            guard doc.overview.goal != goal else { return PlanMutation(document: original, touchedItems: []) }
            doc.overview.goal = goal
            doc.overview.updatedAt = now
            doc.overview.updatedBy = actor
            touched.insert(.overview)

        case let .setIntent(intent):
            guard doc.overview.intent != intent else { return PlanMutation(document: original, touchedItems: []) }
            doc.overview.intent = intent
            doc.overview.updatedAt = now
            doc.overview.updatedBy = actor
            touched.insert(.overview)

        case let .setCurrentState(summary, next, needsHumanCheck):
            var updated = doc.currentState
            if let summary { updated.summary = summary }
            if let next { updated.next = next }
            if let needsHumanCheck { updated.needsHumanCheck = needsHumanCheck }
            guard updated.summary != doc.currentState.summary
                    || updated.next != doc.currentState.next
                    || updated.needsHumanCheck != doc.currentState.needsHumanCheck
            else {
                return PlanMutation(document: original, touchedItems: [])
            }
            updated.updatedAt = now
            updated.updatedBy = actor
            doc.currentState = updated
            touched.insert(.currentState)

        case let .addStep(explicitID, title, instruction, completionCheck, notes, status, priority, blockerStepIDs, blockerNote, beforeStepID):
            let id = try resolveStepID(explicitID, existing: doc.steps.map(\.id))
            let cleanedBlockers = try validateStepReferences(blockerStepIDs, in: doc, excluding: id)
            let active = doc.activeSteps
            let (order, rebalanced) = try orderForNewStep(beforeStepID: beforeStepID, activeSteps: active, now: now, actor: actor)
            if !rebalanced.isEmpty {
                for updatedStep in rebalanced {
                    if let idx = doc.steps.firstIndex(where: { $0.id == updatedStep.id }) {
                        doc.steps[idx] = updatedStep
                        touched.insert(.step(updatedStep.id))
                    }
                }
            }
            let step = PlanStep(
                id: id,
                title: title,
                instruction: instruction,
                completionCheck: completionCheck,
                notes: notes,
                status: status,
                priority: priority,
                order: order,
                blockerStepIDs: cleanedBlockers,
                blockerNote: blockerNote,
                archived: false,
                updatedAt: now,
                updatedBy: actor
            )
            doc.steps.append(step)
            doc.steps = PlanDocument.sortSteps(doc.steps)
            touched.insert(.step(id))
            createdID = id

        case let .updateStep(id, title, instruction, completionCheck, notes, priority, blockerNote):
            guard let idx = doc.steps.firstIndex(where: { $0.id == id }) else {
                throw PlanStoreError.itemNotFound(.step(id))
            }
            var step = doc.steps[idx]
            if let title { step.title = title }
            if let instruction { step.instruction = instruction }
            if let completionCheck { step.completionCheck = completionCheck }
            if let notes { step.notes = notes }
            if let priority { step.priority = priority }
            if let blockerNote { step.blockerNote = blockerNote }
            guard step != doc.steps[idx] else { return PlanMutation(document: original, touchedItems: []) }
            step.updatedAt = now
            step.updatedBy = actor
            doc.steps[idx] = step
            touched.insert(.step(id))

        case let .setStepStatus(id, status):
            guard let idx = doc.steps.firstIndex(where: { $0.id == id }) else {
                throw PlanStoreError.itemNotFound(.step(id))
            }
            guard doc.steps[idx].status != status else { return PlanMutation(document: original, touchedItems: []) }
            doc.steps[idx].status = status
            doc.steps[idx].updatedAt = now
            doc.steps[idx].updatedBy = actor
            touched.insert(.step(id))

        case let .moveStep(id, position):
            guard let stepIdx = doc.steps.firstIndex(where: { $0.id == id }) else {
                throw PlanStoreError.itemNotFound(.step(id))
            }
            let movedStep = doc.steps[stepIdx]
            let pool = doc.steps.filter { $0.archived == movedStep.archived }
            let others = pool.filter { $0.id != id }
            let currentOrderIDs = pool.map(\.id)

            let targetIndex: Int
            switch position {
            case .first:
                targetIndex = 0
            case .last:
                targetIndex = others.count
            case let .before(targetID):
                if targetID == id { return PlanMutation(document: original, touchedItems: []) }
                guard let found = others.firstIndex(where: { $0.id == targetID }) else {
                    throw PlanStoreError.itemNotFound(.step(targetID))
                }
                targetIndex = found
            case let .after(targetID):
                if targetID == id { return PlanMutation(document: original, touchedItems: []) }
                guard let found = others.firstIndex(where: { $0.id == targetID }) else {
                    throw PlanStoreError.itemNotFound(.step(targetID))
                }
                targetIndex = found + 1
            case let .index(rawIndex):
                targetIndex = max(0, min(rawIndex, others.count))
            }

            var desiredOrderIDs = others.map(\.id)
            desiredOrderIDs.insert(id, at: targetIndex)
            guard desiredOrderIDs != currentOrderIDs else {
                return PlanMutation(document: original, touchedItems: [])
            }

            let (newOrder, rebalanced) = computeOrder(at: targetIndex, in: others, movedID: id, now: now, actor: actor)
            if !rebalanced.isEmpty {
                for updatedStep in rebalanced {
                    if let idx = doc.steps.firstIndex(where: { $0.id == updatedStep.id }) {
                        doc.steps[idx] = updatedStep
                        touched.insert(.step(updatedStep.id))
                    }
                }
            }
            doc.steps[stepIdx].order = newOrder
            doc.steps[stepIdx].updatedAt = now
            doc.steps[stepIdx].updatedBy = actor
            touched.insert(.step(id))
            doc.steps = PlanDocument.sortSteps(doc.steps)

        case let .linkStepBlocker(stepID, blockerStepID):
            guard let idx = doc.steps.firstIndex(where: { $0.id == stepID }) else {
                throw PlanStoreError.itemNotFound(.step(stepID))
            }
            guard doc.step(id: blockerStepID) != nil else {
                throw PlanStoreError.itemNotFound(.step(blockerStepID))
            }
            guard stepID != blockerStepID else {
                throw PlanStoreError.invalidBlocker(stepID: stepID, blockerStepID: blockerStepID, reason: "a step cannot block itself")
            }
            if doc.steps[idx].blockerStepIDs.contains(blockerStepID) {
                return PlanMutation(document: original, touchedItems: [])
            }
            if createsBlockerCycle(stepID: stepID, addingBlocker: blockerStepID, in: doc) {
                throw PlanStoreError.circularBlocker(stepID: stepID, blockerStepID: blockerStepID)
            }
            doc.steps[idx].blockerStepIDs.append(blockerStepID)
            doc.steps[idx].updatedAt = now
            doc.steps[idx].updatedBy = actor
            touched.insert(.step(stepID))

        case let .unlinkStepBlocker(stepID, blockerStepID):
            guard let idx = doc.steps.firstIndex(where: { $0.id == stepID }) else {
                throw PlanStoreError.itemNotFound(.step(stepID))
            }
            let beforeCount = doc.steps[idx].blockerStepIDs.count
            doc.steps[idx].blockerStepIDs.removeAll { $0 == blockerStepID }
            guard doc.steps[idx].blockerStepIDs.count != beforeCount else {
                return PlanMutation(document: original, touchedItems: [])
            }
            doc.steps[idx].updatedAt = now
            doc.steps[idx].updatedBy = actor
            touched.insert(.step(stepID))

        case let .setStepArchived(id, archived):
            guard let idx = doc.steps.firstIndex(where: { $0.id == id }) else {
                throw PlanStoreError.itemNotFound(.step(id))
            }
            guard doc.steps[idx].archived != archived else {
                return PlanMutation(document: original, touchedItems: [])
            }
            doc.steps[idx].archived = archived
            doc.steps[idx].updatedAt = now
            doc.steps[idx].updatedBy = actor
            touched.insert(.step(id))

        case let .deleteStep(id):
            guard let idx = doc.steps.firstIndex(where: { $0.id == id }) else {
                throw PlanStoreError.itemNotFound(.step(id))
            }
            doc.steps.remove(at: idx)
            touched.insert(.step(id))

            // Clean up dangling references across other items and mark touched items so undo restores them.
            for i in doc.steps.indices where doc.steps[i].blockerStepIDs.contains(id) {
                doc.steps[i].blockerStepIDs.removeAll { $0 == id }
                doc.steps[i].updatedAt = now
                doc.steps[i].updatedBy = actor
                touched.insert(.step(doc.steps[i].id))
            }
            for i in doc.docs.indices where doc.docs[i].stepIDs.contains(id) {
                doc.docs[i].stepIDs.removeAll { $0 == id }
                doc.docs[i].updatedAt = now
                doc.docs[i].updatedBy = actor
                touched.insert(.doc(doc.docs[i].id))
            }
            for i in doc.decisions.indices where doc.decisions[i].stepIDs.contains(id) {
                doc.decisions[i].stepIDs.removeAll { $0 == id }
                doc.decisions[i].updatedAt = now
                doc.decisions[i].updatedBy = actor
                touched.insert(.decision(doc.decisions[i].id))
            }
            for i in doc.openQuestions.indices where doc.openQuestions[i].stepIDs.contains(id) {
                doc.openQuestions[i].stepIDs.removeAll { $0 == id }
                doc.openQuestions[i].updatedAt = now
                doc.openQuestions[i].updatedBy = actor
                touched.insert(.openQuestion(doc.openQuestions[i].id))
            }
            for i in doc.logEntries.indices where doc.logEntries[i].stepIDs.contains(id) {
                doc.logEntries[i].stepIDs.removeAll { $0 == id }
                doc.logEntries[i].updatedAt = now
                doc.logEntries[i].updatedBy = actor
                touched.insert(.logEntry(doc.logEntries[i].id))
            }

        case .archiveDoneSteps:
            for i in doc.steps.indices where !doc.steps[i].archived && doc.steps[i].status == .done {
                doc.steps[i].archived = true
                doc.steps[i].updatedAt = now
                doc.steps[i].updatedBy = actor
                touched.insert(.step(doc.steps[i].id))
            }

        // MARK: Linked Docs

        case let .addDoc(explicitID, rawPath, title, note, stepIDs):
            let normalizedPath = try PlanLocation.normalizedDocPath(rawPath)
            let id = try resolveDocID(explicitID, path: normalizedPath, existing: doc.docs.map(\.id))
            let cleanedStepIDs = try validateStepReferences(stepIDs, in: doc)
            let cleanedTitle = cleanOptional(title)
            let item = PlanDoc(
                id: id,
                path: normalizedPath,
                title: cleanedTitle,
                note: note,
                stepIDs: cleanedStepIDs,
                archived: false,
                updatedAt: now,
                updatedBy: actor
            )
            doc.docs.append(item)
            doc.docs = PlanDocument.sortDocs(doc.docs)
            touched.insert(.doc(id))
            createdID = id

        case let .updateDoc(id, rawPath, titlePatch, note, stepIDs):
            guard let idx = doc.docs.firstIndex(where: { $0.id == id }) else {
                throw PlanStoreError.itemNotFound(.doc(id))
            }
            var item = doc.docs[idx]
            if let rawPath {
                item.path = try PlanLocation.normalizedDocPath(rawPath)
            }
            if let titlePatch {
                switch titlePatch {
                case let .set(value): item.title = cleanOptional(value)
                case .clear: item.title = nil
                }
            }
            if let note { item.note = note }
            if let stepIDs { item.stepIDs = try validateStepReferences(stepIDs, in: doc) }
            guard item != doc.docs[idx] else { return PlanMutation(document: original, touchedItems: []) }
            item.updatedAt = now
            item.updatedBy = actor
            doc.docs[idx] = item
            doc.docs = PlanDocument.sortDocs(doc.docs)
            touched.insert(.doc(id))

        case let .linkDocToStep(docID, stepID):
            guard let idx = doc.docs.firstIndex(where: { $0.id == docID }) else {
                throw PlanStoreError.itemNotFound(.doc(docID))
            }
            guard doc.step(id: stepID) != nil else {
                throw PlanStoreError.itemNotFound(.step(stepID))
            }
            guard !doc.docs[idx].stepIDs.contains(stepID) else {
                return PlanMutation(document: original, touchedItems: [])
            }
            doc.docs[idx].stepIDs.append(stepID)
            doc.docs[idx].updatedAt = now
            doc.docs[idx].updatedBy = actor
            touched.insert(.doc(docID))

        case let .unlinkDocFromStep(docID, stepID):
            guard let idx = doc.docs.firstIndex(where: { $0.id == docID }) else {
                throw PlanStoreError.itemNotFound(.doc(docID))
            }
            let before = doc.docs[idx].stepIDs.count
            doc.docs[idx].stepIDs.removeAll { $0 == stepID }
            guard doc.docs[idx].stepIDs.count != before else {
                return PlanMutation(document: original, touchedItems: [])
            }
            doc.docs[idx].updatedAt = now
            doc.docs[idx].updatedBy = actor
            touched.insert(.doc(docID))

        case let .setDocArchived(id, archived):
            guard let idx = doc.docs.firstIndex(where: { $0.id == id }) else {
                throw PlanStoreError.itemNotFound(.doc(id))
            }
            guard doc.docs[idx].archived != archived else {
                return PlanMutation(document: original, touchedItems: [])
            }
            doc.docs[idx].archived = archived
            doc.docs[idx].updatedAt = now
            doc.docs[idx].updatedBy = actor
            touched.insert(.doc(id))

        case let .deleteDoc(id):
            guard let idx = doc.docs.firstIndex(where: { $0.id == id }) else {
                throw PlanStoreError.itemNotFound(.doc(id))
            }
            doc.docs.remove(at: idx)
            touched.insert(.doc(id))

        // MARK: Decisions

        case let .addDecision(explicitID, title, body, status, date, stepIDs):
            let id = try resolvePrefixedID(explicitID, prefix: "dec-", existing: doc.decisions.map(\.id))
            let cleanedStepIDs = try validateStepReferences(stepIDs, in: doc)
            let item = PlanDecision(
                id: id,
                title: title,
                body: body,
                status: status,
                date: cleanOptional(date),
                stepIDs: cleanedStepIDs,
                archived: false,
                updatedAt: now,
                updatedBy: actor
            )
            doc.decisions.append(item)
            doc.decisions = PlanDocument.sortDecisions(doc.decisions)
            touched.insert(.decision(id))
            createdID = id

        case let .updateDecision(id, title, body, status, datePatch, stepIDs):
            guard let idx = doc.decisions.firstIndex(where: { $0.id == id }) else {
                throw PlanStoreError.itemNotFound(.decision(id))
            }
            var item = doc.decisions[idx]
            if let title { item.title = title }
            if let body { item.body = body }
            if let status { item.status = status }
            if let datePatch {
                switch datePatch {
                case let .set(value): item.date = cleanOptional(value)
                case .clear: item.date = nil
                }
            }
            if let stepIDs { item.stepIDs = try validateStepReferences(stepIDs, in: doc) }
            guard item != doc.decisions[idx] else { return PlanMutation(document: original, touchedItems: []) }
            item.updatedAt = now
            item.updatedBy = actor
            doc.decisions[idx] = item
            doc.decisions = PlanDocument.sortDecisions(doc.decisions)
            touched.insert(.decision(id))

        case let .linkDecisionToStep(decisionID, stepID):
            guard let idx = doc.decisions.firstIndex(where: { $0.id == decisionID }) else {
                throw PlanStoreError.itemNotFound(.decision(decisionID))
            }
            guard doc.step(id: stepID) != nil else {
                throw PlanStoreError.itemNotFound(.step(stepID))
            }
            guard !doc.decisions[idx].stepIDs.contains(stepID) else {
                return PlanMutation(document: original, touchedItems: [])
            }
            doc.decisions[idx].stepIDs.append(stepID)
            doc.decisions[idx].updatedAt = now
            doc.decisions[idx].updatedBy = actor
            touched.insert(.decision(decisionID))

        case let .unlinkDecisionFromStep(decisionID, stepID):
            guard let idx = doc.decisions.firstIndex(where: { $0.id == decisionID }) else {
                throw PlanStoreError.itemNotFound(.decision(decisionID))
            }
            let before = doc.decisions[idx].stepIDs.count
            doc.decisions[idx].stepIDs.removeAll { $0 == stepID }
            guard doc.decisions[idx].stepIDs.count != before else {
                return PlanMutation(document: original, touchedItems: [])
            }
            doc.decisions[idx].updatedAt = now
            doc.decisions[idx].updatedBy = actor
            touched.insert(.decision(decisionID))

        case let .setDecisionArchived(id, archived):
            guard let idx = doc.decisions.firstIndex(where: { $0.id == id }) else {
                throw PlanStoreError.itemNotFound(.decision(id))
            }
            guard doc.decisions[idx].archived != archived else {
                return PlanMutation(document: original, touchedItems: [])
            }
            doc.decisions[idx].archived = archived
            doc.decisions[idx].updatedAt = now
            doc.decisions[idx].updatedBy = actor
            touched.insert(.decision(id))

        case let .deleteDecision(id):
            guard let idx = doc.decisions.firstIndex(where: { $0.id == id }) else {
                throw PlanStoreError.itemNotFound(.decision(id))
            }
            doc.decisions.remove(at: idx)
            touched.insert(.decision(id))

        // MARK: Open Questions

        case let .addOpenQuestion(explicitID, question, notes, stepIDs):
            let id = try resolvePrefixedID(explicitID, prefix: "q-", existing: doc.openQuestions.map(\.id))
            let cleanedStepIDs = try validateStepReferences(stepIDs, in: doc)
            let item = PlanOpenQuestion(
                id: id,
                question: question,
                notes: notes,
                stepIDs: cleanedStepIDs,
                archived: false,
                updatedAt: now,
                updatedBy: actor
            )
            doc.openQuestions.append(item)
            doc.openQuestions = PlanDocument.sortOpenQuestions(doc.openQuestions)
            touched.insert(.openQuestion(id))
            createdID = id

        case let .updateOpenQuestion(id, question, notes, stepIDs):
            guard let idx = doc.openQuestions.firstIndex(where: { $0.id == id }) else {
                throw PlanStoreError.itemNotFound(.openQuestion(id))
            }
            var item = doc.openQuestions[idx]
            if let question { item.question = question }
            if let notes { item.notes = notes }
            if let stepIDs { item.stepIDs = try validateStepReferences(stepIDs, in: doc) }
            guard item != doc.openQuestions[idx] else { return PlanMutation(document: original, touchedItems: []) }
            item.updatedAt = now
            item.updatedBy = actor
            doc.openQuestions[idx] = item
            touched.insert(.openQuestion(id))

        case let .linkOpenQuestionToStep(questionID, stepID):
            guard let idx = doc.openQuestions.firstIndex(where: { $0.id == questionID }) else {
                throw PlanStoreError.itemNotFound(.openQuestion(questionID))
            }
            guard doc.step(id: stepID) != nil else {
                throw PlanStoreError.itemNotFound(.step(stepID))
            }
            guard !doc.openQuestions[idx].stepIDs.contains(stepID) else {
                return PlanMutation(document: original, touchedItems: [])
            }
            doc.openQuestions[idx].stepIDs.append(stepID)
            doc.openQuestions[idx].updatedAt = now
            doc.openQuestions[idx].updatedBy = actor
            touched.insert(.openQuestion(questionID))

        case let .unlinkOpenQuestionFromStep(questionID, stepID):
            guard let idx = doc.openQuestions.firstIndex(where: { $0.id == questionID }) else {
                throw PlanStoreError.itemNotFound(.openQuestion(questionID))
            }
            let before = doc.openQuestions[idx].stepIDs.count
            doc.openQuestions[idx].stepIDs.removeAll { $0 == stepID }
            guard doc.openQuestions[idx].stepIDs.count != before else {
                return PlanMutation(document: original, touchedItems: [])
            }
            doc.openQuestions[idx].updatedAt = now
            doc.openQuestions[idx].updatedBy = actor
            touched.insert(.openQuestion(questionID))

        case let .setOpenQuestionArchived(id, archived):
            guard let idx = doc.openQuestions.firstIndex(where: { $0.id == id }) else {
                throw PlanStoreError.itemNotFound(.openQuestion(id))
            }
            guard doc.openQuestions[idx].archived != archived else {
                return PlanMutation(document: original, touchedItems: [])
            }
            doc.openQuestions[idx].archived = archived
            doc.openQuestions[idx].updatedAt = now
            doc.openQuestions[idx].updatedBy = actor
            touched.insert(.openQuestion(id))

        case let .deleteOpenQuestion(id):
            guard let idx = doc.openQuestions.firstIndex(where: { $0.id == id }) else {
                throw PlanStoreError.itemNotFound(.openQuestion(id))
            }
            doc.openQuestions.remove(at: idx)
            touched.insert(.openQuestion(id))

        // MARK: Handoff Log

        case let .addLogEntry(explicitID, title, date, stepIDs, body):
            let cleanedDate = cleanOptional(date)
            let datePrefix = cleanedDate ?? PlanJSON.isoCalendarDate(now)
            let id = try resolveLogID(explicitID, datePrefix: datePrefix, existing: doc.logEntries.map(\.id))
            let cleanedStepIDs = try validateStepReferences(stepIDs, in: doc)
            let item = PlanLogEntry(
                id: id,
                title: title,
                date: cleanedDate,
                stepIDs: cleanedStepIDs,
                body: body,
                archived: false,
                createdAt: now,
                updatedAt: now,
                updatedBy: actor
            )
            doc.logEntries.append(item)
            doc.logEntries = PlanDocument.sortLogEntries(doc.logEntries)
            touched.insert(.logEntry(id))
            createdID = id

        case let .updateLogEntry(id, title, datePatch, stepIDs, body):
            guard let idx = doc.logEntries.firstIndex(where: { $0.id == id }) else {
                throw PlanStoreError.itemNotFound(.logEntry(id))
            }
            var item = doc.logEntries[idx]
            if let title { item.title = title }
            if let datePatch {
                switch datePatch {
                case let .set(value): item.date = cleanOptional(value)
                case .clear: item.date = nil
                }
            }
            if let stepIDs { item.stepIDs = try validateStepReferences(stepIDs, in: doc) }
            if let body { item.body = body }
            guard item != doc.logEntries[idx] else { return PlanMutation(document: original, touchedItems: []) }
            item.updatedAt = now
            item.updatedBy = actor
            doc.logEntries[idx] = item
            doc.logEntries = PlanDocument.sortLogEntries(doc.logEntries)
            touched.insert(.logEntry(id))

        case let .linkLogEntryToStep(entryID, stepID):
            guard let idx = doc.logEntries.firstIndex(where: { $0.id == entryID }) else {
                throw PlanStoreError.itemNotFound(.logEntry(entryID))
            }
            guard doc.step(id: stepID) != nil else {
                throw PlanStoreError.itemNotFound(.step(stepID))
            }
            guard !doc.logEntries[idx].stepIDs.contains(stepID) else {
                return PlanMutation(document: original, touchedItems: [])
            }
            doc.logEntries[idx].stepIDs.append(stepID)
            doc.logEntries[idx].updatedAt = now
            doc.logEntries[idx].updatedBy = actor
            touched.insert(.logEntry(entryID))

        case let .unlinkLogEntryFromStep(entryID, stepID):
            guard let idx = doc.logEntries.firstIndex(where: { $0.id == entryID }) else {
                throw PlanStoreError.itemNotFound(.logEntry(entryID))
            }
            let before = doc.logEntries[idx].stepIDs.count
            doc.logEntries[idx].stepIDs.removeAll { $0 == stepID }
            guard doc.logEntries[idx].stepIDs.count != before else {
                return PlanMutation(document: original, touchedItems: [])
            }
            doc.logEntries[idx].updatedAt = now
            doc.logEntries[idx].updatedBy = actor
            touched.insert(.logEntry(entryID))

        case let .setLogEntryArchived(id, archived):
            guard let idx = doc.logEntries.firstIndex(where: { $0.id == id }) else {
                throw PlanStoreError.itemNotFound(.logEntry(id))
            }
            guard doc.logEntries[idx].archived != archived else {
                return PlanMutation(document: original, touchedItems: [])
            }
            doc.logEntries[idx].archived = archived
            doc.logEntries[idx].updatedAt = now
            doc.logEntries[idx].updatedBy = actor
            touched.insert(.logEntry(id))

        case let .deleteLogEntry(id):
            guard let idx = doc.logEntries.firstIndex(where: { $0.id == id }) else {
                throw PlanStoreError.itemNotFound(.logEntry(id))
            }
            doc.logEntries.remove(at: idx)
            touched.insert(.logEntry(id))
        }

        return PlanMutation(document: doc, touchedItems: touched, createdID: createdID)
    }

    // MARK: Helpers

    private static func cleanOptional(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func validateStepReferences(_ stepIDs: [String], in doc: PlanDocument, excluding selfID: String? = nil) throws -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for id in stepIDs {
            if let selfID, id == selfID {
                throw PlanStoreError.invalidBlocker(stepID: selfID, blockerStepID: id, reason: "a step cannot block itself")
            }
            guard doc.step(id: id) != nil else {
                throw PlanStoreError.itemNotFound(.step(id))
            }
            if seen.insert(id).inserted {
                result.append(id)
            }
        }
        return result
    }

    private static func createsBlockerCycle(stepID: String, addingBlocker blockerStepID: String, in doc: PlanDocument) -> Bool {
        var visited: Set<String> = []
        var stack: [String] = [blockerStepID]
        while let current = stack.popLast() {
            if current == stepID { return true }
            guard visited.insert(current).inserted, let step = doc.step(id: current) else { continue }
            stack.append(contentsOf: step.blockerStepIDs)
        }
        return false
    }

    private static func resolveStepID(_ explicit: String?, existing: [String]) throws -> String {
        let taken = Set(existing.map { $0.lowercased() })
        if let explicit {
            let valid = try PlanLocation.validateID(explicit)
            guard !taken.contains(valid.lowercased()) else { throw PlanStoreError.duplicateID(valid) }
            return valid
        }
        var maxNumber = 0
        for id in existing {
            let digits = id.prefix { $0.isNumber }
            if let n = Int(digits), n > maxNumber { maxNumber = n }
        }
        var candidate = maxNumber + 1
        while taken.contains(String(candidate)) { candidate += 1 }
        return String(candidate)
    }

    private static func resolveDocID(_ explicit: String?, path: String, existing: [String]) throws -> String {
        let taken = Set(existing.map { $0.lowercased() })
        if let explicit {
            let valid = try PlanLocation.validateID(explicit)
            guard !taken.contains(valid.lowercased()) else { throw PlanStoreError.duplicateID(valid) }
            return valid
        }
        let stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let base = sanitizeSlug(stem, fallback: "doc")
        if !taken.contains(base) { return base }
        var counter = 2
        while taken.contains("\(base)-\(counter)") { counter += 1 }
        return "\(base)-\(counter)"
    }

    private static func resolvePrefixedID(_ explicit: String?, prefix: String, existing: [String]) throws -> String {
        let taken = Set(existing.map { $0.lowercased() })
        if let explicit {
            let valid = try PlanLocation.validateID(explicit)
            guard !taken.contains(valid.lowercased()) else { throw PlanStoreError.duplicateID(valid) }
            return valid
        }
        var maxNumber = 0
        for id in existing where id.lowercased().hasPrefix(prefix.lowercased()) {
            let suffix = id.dropFirst(prefix.count)
            if let n = Int(suffix), n > maxNumber { maxNumber = n }
        }
        var candidate = maxNumber + 1
        while taken.contains("\(prefix)\(candidate)".lowercased()) { candidate += 1 }
        return "\(prefix)\(candidate)"
    }

    private static func resolveLogID(_ explicit: String?, datePrefix: String, existing: [String]) throws -> String {
        let taken = Set(existing.map { $0.lowercased() })
        if let explicit {
            let valid = try PlanLocation.validateID(explicit)
            guard !taken.contains(valid.lowercased()) else { throw PlanStoreError.duplicateID(valid) }
            return valid
        }
        let cleanDate = sanitizeSlug(datePrefix, fallback: "log")
        let prefix = "\(cleanDate)-"
        var maxNumber = 0
        for id in existing where id.lowercased().hasPrefix(prefix.lowercased()) {
            if let n = Int(id.dropFirst(prefix.count)), n > maxNumber { maxNumber = n }
        }
        var candidate = maxNumber + 1
        while taken.contains("\(prefix)\(candidate)".lowercased()) { candidate += 1 }
        return "\(prefix)\(candidate)"
    }

    private static func sanitizeSlug(_ raw: String, fallback: String) -> String {
        var result = ""
        var lastWasDash = false
        for scalar in raw.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                result.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !lastWasDash, !result.isEmpty {
                result.append("-")
                lastWasDash = true
            }
        }
        let trimmed = result.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? fallback : trimmed
    }

    private static func orderForNewStep(
        beforeStepID: String?,
        activeSteps: [PlanStep],
        now: Date,
        actor: PlanActor
    ) throws -> (Double, [PlanStep]) {
        guard let beforeStepID else {
            let last = activeSteps.last?.order ?? 0
            return (floor(last) + 10, [])
        }
        guard let idx = activeSteps.firstIndex(where: { $0.id == beforeStepID }) else {
            throw PlanStoreError.itemNotFound(.step(beforeStepID))
        }
        return computeOrder(at: idx, in: activeSteps, movedID: nil, now: now, actor: actor)
    }

    private static func computeOrder(
        at index: Int,
        in others: [PlanStep],
        movedID: String?,
        now: Date,
        actor: PlanActor
    ) -> (Double, [PlanStep]) {
        if others.isEmpty { return (10, []) }
        if index == 0 {
            return (floor(others[0].order) - 10, [])
        }
        if index >= others.count {
            return (floor(others[others.count - 1].order) + 10, [])
        }
        let a = others[index - 1].order
        let b = others[index].order
        let gap = b - a
        if gap >= 2 {
            return (floor((a + b) / 2), [])
        }
        if gap > 1e-6 {
            return ((a + b) / 2, [])
        }
        // Gap collapsed (or duplicate orders from a Git merge): rebalance cleanly to 10, 20, 30...
        var rebalanced: [PlanStep] = []
        var movedOrder: Double = 10
        var slot = 1
        for i in 0...others.count {
            if i == index {
                movedOrder = Double(slot * 10)
                slot += 1
            }
            if i < others.count {
                var step = others[i]
                let desired = Double(slot * 10)
                if step.order != desired {
                    step.order = desired
                    step.updatedAt = now
                    step.updatedBy = actor
                    rebalanced.append(step)
                }
                slot += 1
            }
        }
        _ = movedID
        return (movedOrder, rebalanced)
    }
}
