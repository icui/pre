import Foundation

/// A set of plan operations an agent in a Pre chat proposed through `pre-mcp` (propose mode),
/// waiting for the person to accept or reject each one. Stored locally as
/// `.pre/plan-local/proposals/<id>.json`, never inside the plan folder.
public struct PlanProposal: Equatable, Identifiable, Codable, Sendable {
    public enum OperationState: String, Codable, Sendable {
        case pending, accepted, rejected
    }

    public struct Item: Equatable, Identifiable, Codable, Sendable {
        public var id: Int
        public var operation: PlanOperation
        /// `updatedAt` of each existing item this operation touches, as the agent saw it.
        /// Items the proposal itself creates aren't listed.
        public var base: [Stamp]
        public var state: OperationState
        /// Why accepting failed, shown on the row (for example a step that no longer exists).
        public var error: String?

        public init(id: Int, operation: PlanOperation, base: [Stamp], state: OperationState = .pending, error: String? = nil) {
            self.id = id
            self.operation = operation
            self.base = base
            self.state = state
            self.error = error
        }
    }

    public struct Stamp: Equatable, Codable, Sendable {
        public var item: PlanItemKey
        public var updatedAt: Date
        public init(item: PlanItemKey, updatedAt: Date) {
            self.item = item
            self.updatedAt = updatedAt
        }
    }

    public var schemaVersion: Int
    public var id: String
    /// The Pre chat that proposed it (`nil` when the session didn't say).
    public var chatID: String?
    /// The agent, for example `claude`, stamped as `agent:<name>` on accepted items.
    public var agent: String
    public var summary: String
    public var createdAt: Date
    public var items: [Item]
    /// `updatedAt` written by accepting this proposal's own operations, so a later operation
    /// in the same proposal isn't reported out of date because of an earlier accepted one.
    public var acceptedStamps: [Stamp]
    /// The chat message the proposal arrived after, set by Pre when it first sees the proposal,
    /// so the chat shows its card at that point in the transcript (like a run's change card).
    public var afterMessageID: UUID?

    public init(id: String, chatID: String?, agent: String, summary: String, createdAt: Date, items: [Item],
                acceptedStamps: [Stamp] = [], afterMessageID: UUID? = nil) {
        self.schemaVersion = PlanJSON.schemaVersion
        self.id = id
        self.chatID = chatID
        self.agent = agent
        self.summary = summary
        self.createdAt = createdAt
        self.items = items
        self.acceptedStamps = acceptedStamps
        self.afterMessageID = afterMessageID
    }

    public var actor: PlanActor { .agent(agent) }
    public var pendingItems: [Item] { items.filter { $0.state == .pending } }
    public var isSettled: Bool { pendingItems.isEmpty }

    /// Whether an item the operation touches changed since the agent proposed it (by the person,
    /// another agent, or an undo), not counting this proposal's own accepted operations.
    public func isOutOfDate(_ item: Item, in document: PlanDocument) -> Bool {
        // An ID this proposal would create is already taken by something else (the person added
        // an item meanwhile), so this and later operations could land on the wrong item.
        let idTaken = items.contains { earlier in
            earlier.id <= item.id && earlier.state != .accepted
                && earlier.operation.createdKey.map { document.updatedAt(for: $0) != nil } == true
        }
        if idTaken { return true }
        return item.base.contains { stamp in
            guard let current = document.updatedAt(for: stamp.item) else { return true }
            if current == stamp.updatedAt { return false }
            return !acceptedStamps.contains { $0.item == stamp.item && $0.updatedAt == current }
        }
    }

    /// Builds a proposal by dry-running `operations` against `document` in order, so invalid
    /// operations are rejected before anyone sees them. Add operations get their IDs frozen.
    public static func make(
        operations: [PlanOperation],
        summary: String,
        chatID: String?,
        agent: String,
        document: PlanDocument,
        id: String = PlanProposal.newID(),
        at rawNow: Date = Date()
    ) throws -> PlanProposal {
        let now = PlanJSON.normalizeDate(rawNow)
        var working = document
        var items: [Item] = []
        var created: Set<PlanItemKey> = []
        for (index, raw) in operations.enumerated() {
            let mutation: PlanMutation
            do {
                mutation = try PlanOperationEngine.apply(raw, to: working, actor: .agent(agent), at: now)
            } catch {
                throw PlanMCPOperation.DecodeError("Operation \(index + 1) (\(raw.actionTitle)): \(error.localizedDescription)")
            }
            guard mutation.didChange else {
                throw PlanMCPOperation.DecodeError("Operation \(index + 1) (\(raw.actionTitle)) changes nothing in the plan.")
            }
            let operation = mutation.createdID.map(raw.withCreatedID) ?? raw
            let base = mutation.touchedItems
                .filter { !created.contains($0) }
                .compactMap { key in document.updatedAt(for: key).map { Stamp(item: key, updatedAt: $0) } }
                .sorted { $0.item.relativePath < $1.item.relativePath }
            for key in mutation.touchedItems where document.updatedAt(for: key) == nil { created.insert(key) }
            working = mutation.document
            items.append(Item(id: index, operation: operation, base: base))
        }
        return PlanProposal(id: id, chatID: chatID, agent: agent, summary: summary, createdAt: now, items: items)
    }

    public static func newID() -> String {
        "p-" + UUID().uuidString.prefix(8).lowercased()
    }
}

public extension PlanDocument {
    /// `updatedAt` of one item, or `nil` when it doesn't exist.
    func updatedAt(for key: PlanItemKey) -> Date? {
        switch key {
        case .overview: return overview.updatedAt
        case .currentState: return currentState.updatedAt
        case let .step(id): return step(id: id)?.updatedAt
        case let .doc(id): return doc(id: id)?.updatedAt
        case let .decision(id): return decision(id: id)?.updatedAt
        case let .openQuestion(id): return openQuestion(id: id)?.updatedAt
        case let .logEntry(id): return logEntry(id: id)?.updatedAt
        }
    }
}

/// Reads and writes chat proposals in `.pre/plan-local/proposals/` of the main checkout.
public struct PlanProposalStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = FileNode.canonical(directory)
    }

    /// The proposals folder for `workspace`: stays in gitignored `.pre/plan-local/proposals/`.
    /// Local plans share the main checkout's proposals across worktrees; committed plans follow
    /// each worktree's branch.
    public init(workspace: URL, planLocation: ResolvedPlanLocation? = nil) {
        self.init(directory: PlanLocation.proposalsDirectory(for: workspace, planLocation: planLocation))
    }

    public func save(_ proposal: PlanProposal) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var data = try PlanJSON.makeEncoder().encode(proposal)
        data.append(0x0A)
        try data.write(to: url(for: proposal.id), options: .atomic)
    }

    /// All readable proposals, oldest first. Unreadable files are skipped.
    public func loadAll() -> [PlanProposal] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let decoder = PlanJSON.makeDecoder()
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(PlanProposal.self, from: Data(contentsOf: $0)) }
            .sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }

    public func delete(id: String) throws {
        let file = url(for: id)
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }

    /// Applies one pending operation to `plan` as the proposing agent and records it as
    /// accepted. Out-of-date and failing operations stay pending with an error.
    @discardableResult
    public func accept(_ itemID: Int, of proposal: PlanProposal, in plan: PlanStore, at now: Date = Date()) throws -> PlanProposal {
        var updated = proposal
        guard let index = updated.items.firstIndex(where: { $0.id == itemID }), updated.items[index].state == .pending else {
            return proposal
        }
        guard let document = plan.document else { throw PlanStoreError.noPlan }
        if updated.isOutOfDate(updated.items[index], in: document) {
            updated.items[index].error = "Out of date: the plan changed since this was proposed."
            try save(updated)
            return updated
        }
        do {
            let mutation = try plan.apply(updated.items[index].operation, actor: updated.actor, at: now)
            updated.items[index].state = .accepted
            updated.items[index].error = nil
            for key in mutation.touchedItems {
                guard let stamp = mutation.document.updatedAt(for: key) else { continue }
                updated.acceptedStamps.removeAll { $0.item == key }
                updated.acceptedStamps.append(PlanProposal.Stamp(item: key, updatedAt: stamp))
            }
        } catch {
            updated.items[index].error = error.localizedDescription
        }
        try save(updated)
        return updated
    }

    /// Marks one pending operation rejected. The plan isn't touched.
    @discardableResult
    public func reject(_ itemID: Int, of proposal: PlanProposal) throws -> PlanProposal {
        var updated = proposal
        guard let index = updated.items.firstIndex(where: { $0.id == itemID }), updated.items[index].state == .pending else {
            return proposal
        }
        updated.items[index].state = .rejected
        updated.items[index].error = nil
        try save(updated)
        return updated
    }

    private func url(for id: String) -> URL {
        directory.appending(path: "\(id).json", directoryHint: .notDirectory)
    }
}
