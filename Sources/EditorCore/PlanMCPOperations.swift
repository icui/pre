import Foundation

/// Decodes the flat operation objects agents send to `pre-mcp`'s `plan_submit` tool
/// (`{"op": "setStepStatus", "id": "19h", "status": "done"}`) into typed `PlanOperation` values.
///
/// Agents get the edit operations only: no deletes and no Archive Done Steps, so the worst an
/// accepted or direct-mode call can do is archive an item, which the Plan pane can restore.
public enum PlanMCPOperation {
    public struct DecodeError: Error, LocalizedError, Equatable, Sendable {
        public var message: String
        public init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    /// The `op` names `plan_submit` accepts, in the order its schema lists them.
    public static let names = [
        "setGoal", "setIntent", "setCurrentState",
        "addStep", "updateStep", "setStepStatus", "moveStep", "linkStepBlocker", "unlinkStepBlocker", "setStepArchived",
        "addDoc", "updateDoc", "linkDocToStep", "setDocArchived",
        "addDecision", "updateDecision", "linkDecisionToStep", "setDecisionArchived",
        "addOpenQuestion", "updateOpenQuestion", "setOpenQuestionArchived",
        "addLogEntry", "updateLogEntry", "setLogEntryArchived"
    ]

    public static func decode(_ object: [String: Any]) throws -> PlanOperation {
        let fields = Fields(object)
        guard let op = object["op"] as? String else { throw DecodeError("Each operation needs an \"op\" name.") }
        let operation = try decode(op, fields)
        // Ops share one flat schema, so a field meant for another op (updateStep with "status")
        // would otherwise be dropped silently.
        let unused = Set(object.keys).subtracting(fields.read).subtracting(["op"]).sorted()
        if !unused.isEmpty {
            throw DecodeError("\(op) doesn't take \(unused.map { "\"\($0)\"" }.joined(separator: ", ")). Use a separate operation (for example setStepStatus for a step's status).")
        }
        return operation
    }

    private static func decode(_ op: String, _ fields: Fields) throws -> PlanOperation {
        switch op {
        case "setGoal": return .setGoal(try fields.required("goal"))
        case "setIntent": return .setIntent(try fields.required("intent"))
        case "setCurrentState":
            let summary = try fields.string("summary"), next = try fields.string("next")
            let checks = try fields.strings("needsHumanCheck")
            guard summary != nil || next != nil || checks != nil else {
                throw DecodeError("setCurrentState needs summary, next or needsHumanCheck.")
            }
            return .setCurrentState(summary: summary, next: next, needsHumanCheck: checks)
        case "addStep":
            return .addStep(id: try fields.string("id"), title: try fields.required("title"),
                            instruction: try fields.string("instruction") ?? "",
                            completionCheck: try fields.string("completionCheck") ?? "",
                            notes: try fields.string("notes") ?? "",
                            status: try fields.value("status", PlanStep.Status.self) ?? .todo,
                            priority: try fields.value("priority", PlanStep.Priority.self) ?? .normal,
                            blockerStepIDs: try fields.strings("blockerStepIDs") ?? [],
                            blockerNote: try fields.string("blockerNote") ?? "",
                            position: try fields.stepPosition() ?? .last)
        case "updateStep":
            return .updateStep(id: try fields.required("id"), title: try fields.string("title"),
                               instruction: try fields.string("instruction"),
                               completionCheck: try fields.string("completionCheck"),
                               notes: try fields.string("notes"),
                               priority: try fields.value("priority", PlanStep.Priority.self),
                               blockerNote: try fields.string("blockerNote"))
        case "setStepStatus":
            return .setStepStatus(id: try fields.required("id"),
                                  status: try fields.value("status", PlanStep.Status.self) ?? { throw DecodeError("setStepStatus needs a status.") }())
        case "moveStep":
            guard let position = try fields.stepPosition() else {
                throw DecodeError("moveStep needs beforeStepID, afterStepID, or position.")
            }
            return .moveStep(id: try fields.required("id"), position: position)
        case "linkStepBlocker":
            return .linkStepBlocker(stepID: try fields.required("stepID"), blockerStepID: try fields.required("blockerStepID"))
        case "unlinkStepBlocker":
            return .unlinkStepBlocker(stepID: try fields.required("stepID"), blockerStepID: try fields.required("blockerStepID"))
        case "setStepArchived":
            return .setStepArchived(id: try fields.required("id"), archived: try fields.bool("archived") ?? true)
        case "addDoc":
            return .addDoc(id: try fields.string("id"), path: try fields.required("path"), title: try fields.string("title"),
                           note: try fields.string("note") ?? "", stepIDs: try fields.strings("stepIDs") ?? [])
        case "updateDoc":
            return .updateDoc(id: try fields.required("id"), path: try fields.string("path"),
                              title: try fields.string("title").map { $0.isEmpty ? .clear : .set($0) },
                              note: try fields.string("note"), stepIDs: try fields.strings("stepIDs"))
        case "linkDocToStep":
            return .linkDocToStep(docID: try fields.required("docID"), stepID: try fields.required("stepID"))
        case "setDocArchived":
            return .setDocArchived(id: try fields.required("id"), archived: try fields.bool("archived") ?? true)
        case "addDecision":
            return .addDecision(id: try fields.string("id"), title: try fields.required("title"), body: try fields.string("body") ?? "",
                                status: try fields.value("status", PlanDecision.Status.self) ?? .decided,
                                date: try fields.string("date"), stepIDs: try fields.strings("stepIDs") ?? [])
        case "updateDecision":
            return .updateDecision(id: try fields.required("id"), title: try fields.string("title"), body: try fields.string("body"),
                                   status: try fields.value("status", PlanDecision.Status.self),
                                   date: try fields.string("date").map { $0.isEmpty ? .clear : .set($0) },
                                   stepIDs: try fields.strings("stepIDs"))
        case "linkDecisionToStep":
            return .linkDecisionToStep(decisionID: try fields.required("decisionID"), stepID: try fields.required("stepID"))
        case "setDecisionArchived":
            return .setDecisionArchived(id: try fields.required("id"), archived: try fields.bool("archived") ?? true)
        case "addOpenQuestion":
            return .addOpenQuestion(id: try fields.string("id"), question: try fields.required("question"),
                                    notes: try fields.string("notes") ?? "", stepIDs: try fields.strings("stepIDs") ?? [])
        case "updateOpenQuestion":
            return .updateOpenQuestion(id: try fields.required("id"), question: try fields.string("question"),
                                       notes: try fields.string("notes"), stepIDs: try fields.strings("stepIDs"))
        case "setOpenQuestionArchived":
            return .setOpenQuestionArchived(id: try fields.required("id"), archived: try fields.bool("archived") ?? true)
        case "addLogEntry":
            return .addLogEntry(id: try fields.string("id"), title: try fields.required("title"), date: try fields.string("date"),
                                stepIDs: try fields.strings("stepIDs") ?? [], body: try fields.string("body") ?? "")
        case "updateLogEntry":
            return .updateLogEntry(id: try fields.required("id"), title: try fields.string("title"),
                                   date: try fields.string("date").map { $0.isEmpty ? .clear : .set($0) },
                                   stepIDs: try fields.strings("stepIDs"), body: try fields.string("body"))
        case "setLogEntryArchived":
            return .setLogEntryArchived(id: try fields.required("id"), archived: try fields.bool("archived") ?? true)
        default:
            throw DecodeError("Unknown op \"\(op)\". Use one of: \(names.joined(separator: ", ")).")
        }
    }

    /// The JSON Schema for one `plan_submit` operation, listed in `tools/list`.
    public static var schema: [String: Any] {
        let string: [String: Any] = ["type": "string"]
        let strings: [String: Any] = ["type": "array", "items": string]
        func choice(_ values: [String]) -> [String: Any] { ["type": "string", "enum": values] }
        let properties: [String: Any] = [
            "op": choice(names),
            "id": ["type": "string", "description": "Item ID. Optional for add ops: Pre assigns one and the reply lists it."],
            "goal": string, "intent": string, "summary": string, "next": string,
            "needsHumanCheck": strings,
            "title": string, "instruction": string, "completionCheck": string, "notes": string,
            "status": ["type": "string", "description": "Steps: todo, started, blocked, done, deferred. Decisions: decided, proposed, deferred."],
            "priority": choice(PlanStep.Priority.allCases.map(\.rawValue)),
            "blockerStepIDs": strings, "blockerNote": string,
            "beforeStepID": string, "afterStepID": string, "position": [
                "type": "string", "enum": ["first", "last"],
                "description": "addStep and moveStep take one of beforeStepID, afterStepID or position. addStep defaults to last."
            ],
            "stepID": string, "blockerStepID": string, "docID": string, "decisionID": string,
            "path": ["type": "string", "description": "Workspace-relative path of a linked doc."],
            "note": string, "body": string, "question": string,
            "date": ["type": "string", "description": "YYYY-MM-DD"],
            "stepIDs": strings,
            "archived": ["type": "boolean"]
        ]
        return ["type": "object", "properties": properties, "required": ["op"]]
    }

    private final class Fields {
        let object: [String: Any]
        /// Keys the operation looked at; anything else in `object` isn't for this op.
        private(set) var read: Set<String> = []
        init(_ object: [String: Any]) { self.object = object }

        func string(_ key: String) throws -> String? {
            read.insert(key)
            guard let raw = object[key], !(raw is NSNull) else { return nil }
            guard let value = raw as? String else { throw DecodeError("\"\(key)\" must be a string.") }
            return value
        }

        func stepPosition() throws -> PlanStepPosition? {
            let before = try string("beforeStepID"), after = try string("afterStepID"), position = try string("position")
            switch (before, after, position) {
            case (nil, nil, nil): return nil
            case let (id?, nil, nil): return .before(id)
            case let (nil, id?, nil): return .after(id)
            case (nil, nil, "first"): return .first
            case (nil, nil, "last"): return .last
            case (nil, nil, _): throw DecodeError("position must be first or last.")
            default: throw DecodeError("Use only one of beforeStepID, afterStepID, or position.")
            }
        }

        func required(_ key: String) throws -> String {
            guard let value = try string(key), !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw DecodeError("\(object["op"] as? String ?? "This operation") needs \"\(key)\".")
            }
            return value
        }

        func strings(_ key: String) throws -> [String]? {
            read.insert(key)
            guard let raw = object[key], !(raw is NSNull) else { return nil }
            guard let value = raw as? [String] else { throw DecodeError("\"\(key)\" must be an array of strings.") }
            return value
        }

        func bool(_ key: String) throws -> Bool? {
            read.insert(key)
            guard let raw = object[key], !(raw is NSNull) else { return nil }
            guard let value = raw as? Bool else { throw DecodeError("\"\(key)\" must be true or false.") }
            return value
        }

        func value<T: RawRepresentable>(_ key: String, _ type: T.Type) throws -> T? where T.RawValue == String {
            guard let raw = try string(key) else { return nil }
            guard let value = T(rawValue: raw) else { throw DecodeError("\"\(raw)\" isn't a valid \(key).") }
            return value
        }
    }
}

public extension PlanOperation {
    /// The same add operation with the ID it was given on a dry run, so later operations in a
    /// proposal can refer to it and accepting it later creates exactly that item.
    func withCreatedID(_ id: String) -> PlanOperation {
        switch self {
        case let .addStep(_, title, instruction, completionCheck, notes, status, priority, blockers, blockerNote, position):
            return .addStep(id: id, title: title, instruction: instruction, completionCheck: completionCheck, notes: notes,
                            status: status, priority: priority, blockerStepIDs: blockers, blockerNote: blockerNote, position: position)
        case let .addDoc(_, path, title, note, stepIDs):
            return .addDoc(id: id, path: path, title: title, note: note, stepIDs: stepIDs)
        case let .addDecision(_, title, body, status, date, stepIDs):
            return .addDecision(id: id, title: title, body: body, status: status, date: date, stepIDs: stepIDs)
        case let .addOpenQuestion(_, question, notes, stepIDs):
            return .addOpenQuestion(id: id, question: question, notes: notes, stepIDs: stepIDs)
        case let .addLogEntry(_, title, date, stepIDs, body):
            return .addLogEntry(id: id, title: title, date: date, stepIDs: stepIDs, body: body)
        default:
            return self
        }
    }

    /// The item an add operation creates (with its ID frozen), or `nil`.
    var createdKey: PlanItemKey? {
        switch self {
        case let .addStep(id, _, _, _, _, _, _, _, _, _): return id.map(PlanItemKey.step)
        case let .addDoc(id, _, _, _, _): return id.map(PlanItemKey.doc)
        case let .addDecision(id, _, _, _, _, _): return id.map(PlanItemKey.decision)
        case let .addOpenQuestion(id, _, _, _): return id.map(PlanItemKey.openQuestion)
        case let .addLogEntry(id, _, _, _, _): return id.map(PlanItemKey.logEntry)
        default: return nil
        }
    }

    /// The text a proposal row shows under its title so the person sees what accepting writes:
    /// one "Field: value" paragraph per field the operation sets. `nil` when there's no text.
    var proposalDetail: String? {
        var fields: [(String, String?)] = []
        switch self {
        case let .setIntent(intent): fields = [("Intent", intent)]
        case let .setCurrentState(summary, next, checks):
            fields = [("Summary", summary), ("Next", next), ("Needs human check", checks?.map { "- \($0)" }.joined(separator: "\n"))]
        case let .addStep(_, _, instruction, check, notes, status, priority, blockers, blockerNote, _):
            fields = [("Instruction", instruction), ("Completion check", check), ("Notes", notes),
                      ("Status", status == .todo ? nil : status.displayName),
                      ("Priority", priority == .normal ? nil : priority.displayName),
                      ("Blocked by", blockers.joined(separator: ", ")), ("Blocker note", blockerNote)]
        case let .updateStep(_, title, instruction, check, notes, priority, blockerNote):
            fields = [("Title", title), ("Instruction", instruction), ("Completion check", check), ("Notes", notes),
                      ("Priority", priority?.displayName), ("Blocker note", blockerNote)]
        case let .addDoc(_, _, title, note, stepIDs):
            fields = [("Title", title), ("Note", note), ("Steps", stepIDs.joined(separator: ", "))]
        case let .updateDoc(_, path, title, note, stepIDs):
            let titleText: String? = switch title { case let .set(value): value; case .clear: "(none)"; case nil: nil }
            fields = [("Path", path), ("Title", titleText), ("Note", note), ("Steps", stepIDs?.joined(separator: ", "))]
        case let .addDecision(_, _, body, status, date, stepIDs):
            fields = [("Status", status.displayName), ("Date", date), ("Steps", stepIDs.joined(separator: ", ")), ("Body", body)]
        case let .updateDecision(_, title, body, status, date, stepIDs):
            let dateText: String? = switch date { case let .set(value): value; case .clear: "(none)"; case nil: nil }
            fields = [("Title", title), ("Status", status?.displayName), ("Date", dateText),
                      ("Steps", stepIDs?.joined(separator: ", ")), ("Body", body)]
        case let .addOpenQuestion(_, _, notes, stepIDs):
            fields = [("Steps", stepIDs.joined(separator: ", ")), ("Notes", notes)]
        case let .updateOpenQuestion(_, question, notes, stepIDs):
            fields = [("Question", question), ("Steps", stepIDs?.joined(separator: ", ")), ("Notes", notes)]
        case let .addLogEntry(_, _, date, stepIDs, body):
            fields = [("Date", date), ("Steps", stepIDs.joined(separator: ", ")), ("Body", body)]
        case let .updateLogEntry(_, title, date, stepIDs, body):
            let dateText: String? = switch date { case let .set(value): value; case .clear: "(none)"; case nil: nil }
            fields = [("Title", title), ("Date", dateText), ("Steps", stepIDs?.joined(separator: ", ")), ("Body", body)]
        default: break
        }
        // An edit that empties a field must still say so; an add's empty defaults are just noise.
        let isEdit: Bool = switch self {
        case .setIntent, .setCurrentState, .updateStep, .updateDoc, .updateDecision, .updateOpenQuestion, .updateLogEntry: true
        default: false
        }
        let lines = fields.compactMap { label, value -> String? in
            guard let value else { return nil }
            if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return isEdit ? "\(label): (empty)" : nil }
            return "\(label): \(value)"
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// One line for a proposal row, for example "Mark Step Done: 19h" or "Add Log Entry: Plan access".
    var proposalDescription: String {
        let subject: String?
        switch self {
        case let .setGoal(goal): subject = goal
        case .setIntent, .setCurrentState, .archiveDoneSteps: subject = nil
        case let .addStep(id, title, _, _, _, _, _, _, _, _): subject = id.map { "\($0) \(title)" } ?? title
        case let .updateStep(id, _, _, _, _, _, _), let .setStepStatus(id, _), let .moveStep(id, _),
             let .setStepArchived(id, _), let .deleteStep(id):
            subject = id
        case let .linkStepBlocker(stepID, blocker), let .unlinkStepBlocker(stepID, blocker): subject = "\(stepID) ← \(blocker)"
        case let .addDoc(_, path, _, _, _): subject = path
        case let .addDecision(_, title, _, _, _, _), let .addLogEntry(_, title, _, _, _): subject = title
        case let .addOpenQuestion(_, question, _, _): subject = question
        case let .updateDoc(id, _, _, _, _), let .setDocArchived(id, _), let .deleteDoc(id),
             let .updateDecision(id, _, _, _, _, _), let .setDecisionArchived(id, _), let .deleteDecision(id),
             let .updateOpenQuestion(id, _, _, _), let .setOpenQuestionArchived(id, _), let .deleteOpenQuestion(id),
             let .updateLogEntry(id, _, _, _, _), let .setLogEntryArchived(id, _), let .deleteLogEntry(id):
            subject = id
        case let .linkDocToStep(itemID, stepID), let .unlinkDocFromStep(itemID, stepID),
             let .linkDecisionToStep(itemID, stepID), let .unlinkDecisionFromStep(itemID, stepID),
             let .linkOpenQuestionToStep(itemID, stepID), let .unlinkOpenQuestionFromStep(itemID, stepID),
             let .linkLogEntryToStep(itemID, stepID), let .unlinkLogEntryFromStep(itemID, stepID):
            subject = "\(itemID) → \(stepID)"
        }
        guard let subject, !subject.isEmpty else { return actionTitle }
        return "\(actionTitle): \(subject)"
    }
}
