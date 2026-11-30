import Foundation

/// Who last modified a plan item: the human or an agent (for example `agent:claude`).
public enum PlanActor: Equatable, Hashable, Sendable {
    case human
    case agent(String)

    public var displayName: String {
        switch self {
        case .human:
            return "You"
        case let .agent(name):
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Agent" : trimmed
        }
    }

    public var rawValue: String {
        switch self {
        case .human:
            return "human"
        case let .agent(name):
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "agent" : "agent:\(trimmed)"
        }
    }

    public init?(rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "human" {
            self = .human
        } else if trimmed == "agent" {
            self = .agent("")
        } else if trimmed.hasPrefix("agent:") {
            let name = String(trimmed.dropFirst("agent:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            self = .agent(name)
        } else {
            return nil
        }
    }
}

extension PlanActor: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let actor = PlanActor(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid PlanActor value: \(raw)"
            )
        }
        self = actor
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// Shared JSON formatting and millisecond-stable RFC 3339 date handling for plan files.
public enum PlanJSON {
    public static let schemaVersion = 1

    private static var fractionalStyle: Date.ISO8601FormatStyle {
        Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    }

    private static var wholeSecondStyle: Date.ISO8601FormatStyle {
        Date.ISO8601FormatStyle(includingFractionalSeconds: false)
    }

    /// Rounds `date` to whole milliseconds so in-memory timestamps compare bit-for-bit equal
    /// to timestamps formatted as RFC 3339 `.SSS` and reloaded from disk.
    public static func normalizeDate(_ date: Date) -> Date {
        let ms = Int64((date.timeIntervalSince1970 * 1000.0).rounded())
        return Date(timeIntervalSince1970: Double(ms) / 1000.0)
    }

    public static func formatDate(_ date: Date) -> String {
        let totalMs = Int64((date.timeIntervalSince1970 * 1000.0).rounded())
        var wholeSeconds = totalMs / 1000
        var millis = totalMs % 1000
        if millis < 0 {
            millis += 1000
            wholeSeconds -= 1
        }
        let whole = wholeSecondStyle.format(Date(timeIntervalSince1970: Double(wholeSeconds)))
        let suffix = String(format: ".%03dZ", Int(millis))
        return whole.hasSuffix("Z") ? String(whole.dropLast()) + suffix : whole
    }

    public static func parseDate(_ string: String) -> Date? {
        if let parsed = try? fractionalStyle.parse(string) {
            return normalizeDate(parsed)
        }
        if let parsed = try? wholeSecondStyle.parse(string) {
            return normalizeDate(parsed)
        }
        return nil
    }

    /// Formats `date` as a UTC `YYYY-MM-DD` calendar date string.
    public static func isoCalendarDate(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 1970, comps.month ?? 1, comps.day ?? 1)
    }

    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(formatDate(date))
        }
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            guard let parsed = parseDate(raw) else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Invalid ISO-8601 date: \(raw)"
                )
            }
            return parsed
        }
        return decoder
    }
}

/// Top-level goal and product intent prose stored in `plan.json`.
public struct PlanOverview: Equatable, Codable, Sendable {
    public var schemaVersion: Int
    public var goal: String
    public var intent: String
    public var updatedAt: Date
    public var updatedBy: PlanActor

    public init(
        schemaVersion: Int = PlanJSON.schemaVersion,
        goal: String,
        intent: String = "",
        updatedAt: Date,
        updatedBy: PlanActor
    ) {
        self.schemaVersion = schemaVersion
        self.goal = goal
        self.intent = intent
        self.updatedAt = PlanJSON.normalizeDate(updatedAt)
        self.updatedBy = updatedBy
    }
}

/// Current working state, next instruction, and items needing human verification (`current-state.json`).
public struct PlanCurrentState: Equatable, Codable, Sendable {
    public var schemaVersion: Int
    public var summary: String
    public var next: String
    public var needsHumanCheck: [String]
    public var updatedAt: Date
    public var updatedBy: PlanActor

    public init(
        schemaVersion: Int = PlanJSON.schemaVersion,
        summary: String = "",
        next: String = "",
        needsHumanCheck: [String] = [],
        updatedAt: Date,
        updatedBy: PlanActor
    ) {
        self.schemaVersion = schemaVersion
        self.summary = summary
        self.next = next
        self.needsHumanCheck = needsHumanCheck
        self.updatedAt = PlanJSON.normalizeDate(updatedAt)
        self.updatedBy = updatedBy
    }
}

/// One step in the plan (`steps/<id>.json`).
public struct PlanStep: Equatable, Identifiable, Codable, Sendable {
    public enum Status: String, Codable, CaseIterable, Sendable {
        case todo
        case started
        case blocked
        case done
        case deferred

        public var displayName: String {
            switch self {
            case .todo: return "To Do"
            case .started: return "Started"
            case .blocked: return "Blocked"
            case .done: return "Done"
            case .deferred: return "Deferred"
            }
        }
    }

    public enum Priority: String, Codable, CaseIterable, Sendable {
        case normal
        case low
        case future

        public var displayName: String {
            switch self {
            case .normal: return "Normal"
            case .low: return "Low Priority"
            case .future: return "Future"
            }
        }
    }

    public var schemaVersion: Int
    public var id: String
    public var title: String
    public var instruction: String
    public var completionCheck: String
    public var notes: String
    public var status: Status
    public var priority: Priority
    /// Sequence key kept separate from `id` so steps can be reordered without renaming IDs.
    public var order: Double
    /// IDs of other steps blocking this step.
    public var blockerStepIDs: [String]
    /// Optional free-text blocker note (for example an external dependency).
    public var blockerNote: String
    public var archived: Bool
    public var updatedAt: Date
    public var updatedBy: PlanActor

    public init(
        schemaVersion: Int = PlanJSON.schemaVersion,
        id: String,
        title: String,
        instruction: String = "",
        completionCheck: String = "",
        notes: String = "",
        status: Status = .todo,
        priority: Priority = .normal,
        order: Double,
        blockerStepIDs: [String] = [],
        blockerNote: String = "",
        archived: Bool = false,
        updatedAt: Date,
        updatedBy: PlanActor
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.title = title
        self.instruction = instruction
        self.completionCheck = completionCheck
        self.notes = notes
        self.status = status
        self.priority = priority
        self.order = order
        self.blockerStepIDs = blockerStepIDs
        self.blockerNote = blockerNote
        self.archived = archived
        self.updatedAt = PlanJSON.normalizeDate(updatedAt)
        self.updatedBy = updatedBy
    }
}

/// A linked workspace-relative Markdown specification or reference document (`docs/<id>.json`).
public struct PlanDoc: Equatable, Identifiable, Codable, Sendable {
    public var schemaVersion: Int
    public var id: String
    /// Workspace-relative POSIX path, for example `DESIGN.md` or `docs/archive/DESIGN-history.md`.
    public var path: String
    public var title: String?
    public var note: String
    public var stepIDs: [String]
    public var archived: Bool
    public var updatedAt: Date
    public var updatedBy: PlanActor

    public init(
        schemaVersion: Int = PlanJSON.schemaVersion,
        id: String,
        path: String,
        title: String? = nil,
        note: String = "",
        stepIDs: [String] = [],
        archived: Bool = false,
        updatedAt: Date,
        updatedBy: PlanActor
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.path = path
        self.title = title
        self.note = note
        self.stepIDs = stepIDs
        self.archived = archived
        self.updatedAt = PlanJSON.normalizeDate(updatedAt)
        self.updatedBy = updatedBy
    }

    public var displayTitle: String {
        if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return title
        }
        return (path as NSString).lastPathComponent
    }
}

/// An architectural or product decision (`decisions/<id>.json`).
public struct PlanDecision: Equatable, Identifiable, Codable, Sendable {
    public enum Status: String, Codable, CaseIterable, Sendable {
        case decided
        case proposed
        case deferred

        public var displayName: String {
            switch self {
            case .decided: return "Decided"
            case .proposed: return "Proposed"
            case .deferred: return "Deferred"
            }
        }
    }

    public var schemaVersion: Int
    public var id: String
    public var title: String
    public var body: String
    public var status: Status
    public var date: String?
    public var stepIDs: [String]
    public var archived: Bool
    public var updatedAt: Date
    public var updatedBy: PlanActor

    public init(
        schemaVersion: Int = PlanJSON.schemaVersion,
        id: String,
        title: String,
        body: String = "",
        status: Status = .decided,
        date: String? = nil,
        stepIDs: [String] = [],
        archived: Bool = false,
        updatedAt: Date,
        updatedBy: PlanActor
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.title = title
        self.body = body
        self.status = status
        self.date = date
        self.stepIDs = stepIDs
        self.archived = archived
        self.updatedAt = PlanJSON.normalizeDate(updatedAt)
        self.updatedBy = updatedBy
    }
}

/// An open question tracked alongside decisions (`questions/<id>.json`).
public struct PlanOpenQuestion: Equatable, Identifiable, Codable, Sendable {
    public var schemaVersion: Int
    public var id: String
    public var question: String
    public var notes: String
    public var stepIDs: [String]
    public var archived: Bool
    public var updatedAt: Date
    public var updatedBy: PlanActor

    public init(
        schemaVersion: Int = PlanJSON.schemaVersion,
        id: String,
        question: String,
        notes: String = "",
        stepIDs: [String] = [],
        archived: Bool = false,
        updatedAt: Date,
        updatedBy: PlanActor
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.question = question
        self.notes = notes
        self.stepIDs = stepIDs
        self.archived = archived
        self.updatedAt = PlanJSON.normalizeDate(updatedAt)
        self.updatedBy = updatedBy
    }
}

/// One handoff log entry (`log/<id>.json`).
public struct PlanLogEntry: Equatable, Identifiable, Codable, Sendable {
    public var schemaVersion: Int
    public var id: String
    public var title: String
    public var date: String?
    public var stepIDs: [String]
    public var body: String
    public var archived: Bool
    public var createdAt: Date
    public var updatedAt: Date
    public var updatedBy: PlanActor

    public init(
        schemaVersion: Int = PlanJSON.schemaVersion,
        id: String,
        title: String,
        date: String? = nil,
        stepIDs: [String] = [],
        body: String = "",
        archived: Bool = false,
        createdAt: Date,
        updatedAt: Date,
        updatedBy: PlanActor
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.title = title
        self.date = date
        self.stepIDs = stepIDs
        self.body = body
        self.archived = archived
        self.createdAt = PlanJSON.normalizeDate(createdAt)
        self.updatedAt = PlanJSON.normalizeDate(updatedAt)
        self.updatedBy = updatedBy
    }
}

/// A complete in-memory snapshot of the structured plan store.
public struct PlanDocument: Equatable, Sendable {
    public enum StepGroup: String, CaseIterable, Sendable {
        case now
        case next
        case later
        case done

        public var displayName: String {
            switch self {
            case .now: return "Now"
            case .next: return "Next"
            case .later: return "Later"
            case .done: return "Done"
            }
        }
    }

    public var overview: PlanOverview
    public var currentState: PlanCurrentState
    public var steps: [PlanStep]
    public var docs: [PlanDoc]
    public var decisions: [PlanDecision]
    public var openQuestions: [PlanOpenQuestion]
    public var logEntries: [PlanLogEntry]

    public init(
        overview: PlanOverview,
        currentState: PlanCurrentState,
        steps: [PlanStep] = [],
        docs: [PlanDoc] = [],
        decisions: [PlanDecision] = [],
        openQuestions: [PlanOpenQuestion] = [],
        logEntries: [PlanLogEntry] = []
    ) {
        self.overview = overview
        self.currentState = currentState
        self.steps = Self.sortSteps(steps)
        self.docs = Self.sortDocs(docs)
        self.decisions = Self.sortDecisions(decisions)
        self.openQuestions = Self.sortOpenQuestions(openQuestions)
        self.logEntries = Self.sortLogEntries(logEntries)
    }

    public static func sortSteps(_ items: [PlanStep]) -> [PlanStep] {
        items.sorted { lhs, rhs in
            if lhs.order != rhs.order { return lhs.order < rhs.order }
            return lhs.id.localizedStandardCompare(rhs.id) == .orderedAscending
        }
    }

    public static func sortDocs(_ items: [PlanDoc]) -> [PlanDoc] {
        items.sorted { lhs, rhs in
            if lhs.path != rhs.path { return lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending }
            return lhs.id.localizedStandardCompare(rhs.id) == .orderedAscending
        }
    }

    public static func sortDecisions(_ items: [PlanDecision]) -> [PlanDecision] {
        items.sorted { lhs, rhs in
            let ld = lhs.date ?? ""
            let rd = rhs.date ?? ""
            if ld != rd { return ld > rd }
            return lhs.id.localizedStandardCompare(rhs.id) == .orderedAscending
        }
    }

    public static func sortOpenQuestions(_ items: [PlanOpenQuestion]) -> [PlanOpenQuestion] {
        items.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    public static func sortLogEntries(_ items: [PlanLogEntry]) -> [PlanLogEntry] {
        items.sorted { lhs, rhs in
            let ld = lhs.date ?? PlanJSON.isoCalendarDate(lhs.createdAt)
            let rd = rhs.date ?? PlanJSON.isoCalendarDate(rhs.createdAt)
            if ld != rd { return ld > rd }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.id.localizedStandardCompare(rhs.id) == .orderedDescending
        }
    }

    // MARK: Active / Archived Views

    public var activeSteps: [PlanStep] { steps.filter { !$0.archived } }
    public var archivedSteps: [PlanStep] { steps.filter(\.archived) }
    public var activeDocs: [PlanDoc] { docs.filter { !$0.archived } }
    public var archivedDocs: [PlanDoc] { docs.filter(\.archived) }
    public var activeDecisions: [PlanDecision] { decisions.filter { !$0.archived } }
    public var archivedDecisions: [PlanDecision] { decisions.filter(\.archived) }
    public var activeOpenQuestions: [PlanOpenQuestion] { openQuestions.filter { !$0.archived } }
    public var archivedOpenQuestions: [PlanOpenQuestion] { openQuestions.filter(\.archived) }
    public var activeLogEntries: [PlanLogEntry] { logEntries.filter { !$0.archived } }
    public var archivedLogEntries: [PlanLogEntry] { logEntries.filter(\.archived) }

    public static func group(for step: PlanStep) -> StepGroup {
        switch step.status {
        case .started, .blocked:
            return .now
        case .done:
            return .done
        case .deferred:
            return .later
        case .todo:
            return step.priority == .normal ? .next : .later
        }
    }

    public func steps(in group: StepGroup) -> [PlanStep] {
        activeSteps.filter { Self.group(for: $0) == group }
    }

    /// Primary next step to surface in the sidebar detail:
    /// first started step, else first normal-priority todo step, else first blocked step, else first todo step.
    public var nextStep: PlanStep? {
        let active = activeSteps
        return active.first { $0.status == .started }
            ?? active.first { $0.status == .todo && $0.priority == .normal }
            ?? active.first { $0.status == .blocked }
            ?? active.first { $0.status == .todo }
    }

    // MARK: Lookups & Cross-references

    public func step(id: String) -> PlanStep? { steps.first { $0.id == id } }
    public func doc(id: String) -> PlanDoc? { docs.first { $0.id == id } }
    public func decision(id: String) -> PlanDecision? { decisions.first { $0.id == id } }
    public func openQuestion(id: String) -> PlanOpenQuestion? { openQuestions.first { $0.id == id } }
    public func logEntry(id: String) -> PlanLogEntry? { logEntries.first { $0.id == id } }

    public func docs(forStep stepID: String) -> [PlanDoc] {
        activeDocs.filter { $0.stepIDs.contains(stepID) }
    }

    public func decisions(forStep stepID: String) -> [PlanDecision] {
        activeDecisions.filter { $0.stepIDs.contains(stepID) }
    }

    public func openQuestions(forStep stepID: String) -> [PlanOpenQuestion] {
        activeOpenQuestions.filter { $0.stepIDs.contains(stepID) }
    }

    public func logEntries(forStep stepID: String) -> [PlanLogEntry] {
        activeLogEntries.filter { $0.stepIDs.contains(stepID) }
    }

    public func blockingSteps(forStep stepID: String) -> [PlanStep] {
        guard let step = step(id: stepID) else { return [] }
        return step.blockerStepIDs.compactMap { self.step(id: $0) }
    }

    public func blockedSteps(byStep stepID: String) -> [PlanStep] {
        activeSteps.filter { $0.blockerStepIDs.contains(stepID) }
    }

    /// Short prompt for Start in Chat: delegates by step ID so the agent reads fresh details via `pre-mcp`.
    public func delegationPrompt(forStepID stepID: String) -> String? {
        guard let step = step(id: stepID) else { return nil }
        let title = step.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? "Work on step \(step.id)" : "Work on step \(step.id): \(title)"
    }

    /// Full step detail for `plan_get_step`: the step's instruction, check, notes, blockers,
    /// current state, linked decisions, and linked doc paths.
    public func stepDetailText(forStepID stepID: String) -> String? {
        guard let step = step(id: stepID) else { return nil }
        var sections: [String] = []
        sections.append("Step \(step.id): \(step.title)")
        if !step.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sections.append("Instruction:\n\(step.instruction)")
        }
        if !step.completionCheck.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sections.append("Completion check:\n\(step.completionCheck)")
        }
        if !step.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sections.append("Notes:\n\(step.notes)")
        }
        let blockers = blockingSteps(forStep: stepID).map { "\($0.id) (\($0.title))" }
            + (step.blockerNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? [] : [step.blockerNote])
        if !blockers.isEmpty {
            sections.append("Blockers:\n" + blockers.map { "- \($0)" }.joined(separator: "\n"))
        }
        let stateLines = [currentState.summary, currentState.next]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !stateLines.isEmpty {
            sections.append("Current state:\n" + stateLines.joined(separator: "\n\n"))
        }
        let relatedDecisions = decisions(forStep: stepID)
        if !relatedDecisions.isEmpty {
            let lines = relatedDecisions.map { decision -> String in
                let detail = decision.body.trimmingCharacters(in: .whitespacesAndNewlines)
                return detail.isEmpty
                    ? "- [\(decision.status.rawValue)] \(decision.title)"
                    : "- [\(decision.status.rawValue)] \(decision.title): \(detail)"
            }
            sections.append("Related decisions:\n" + lines.joined(separator: "\n"))
        }
        let relatedDocs = docs(forStep: stepID)
        if !relatedDocs.isEmpty {
            let lines = relatedDocs.map { doc -> String in
                let note = doc.note.trimmingCharacters(in: .whitespacesAndNewlines)
                return note.isEmpty ? "- \(doc.path)" : "- \(doc.path) — \(note)"
            }
            sections.append("Linked docs:\n" + lines.joined(separator: "\n"))
        }
        return sections.joined(separator: "\n\n")
    }

    /// Concise summary text for chat context attachment (never written to disk as Markdown).
    public var summaryText: String {
        var lines: [String] = ["Goal: \(overview.goal)"]
        let intent = overview.intent.trimmingCharacters(in: .whitespacesAndNewlines)
        if !intent.isEmpty {
            lines.append("")
            lines.append(intent)
        }
        if !activeSteps.isEmpty {
            lines.append("")
            lines.append("Steps:")
            for step in activeSteps {
                let priority = step.priority == .normal ? "" : ", \(step.priority.rawValue)"
                lines.append("- \(step.id) [\(step.status.rawValue)\(priority)] \(step.title)")
            }
        }
        if !activeDocs.isEmpty {
            lines.append("")
            lines.append("Linked docs:")
            for doc in activeDocs {
                lines.append("- \(doc.path)")
            }
        }
        let next = currentState.next.trimmingCharacters(in: .whitespacesAndNewlines)
        if !next.isEmpty {
            lines.append("")
            lines.append("Next: \(next)")
        }
        return lines.joined(separator: "\n")
    }
}
