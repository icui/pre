import Foundation
import PreHostClient

/// The plan tools `pre-mcp` serves over stdio MCP (newline-delimited JSON-RPC 2.0).
///
/// - **Propose mode** (`--mode propose`, what Pre passes to its own chats): `plan_submit`
///   validates the operations and saves them as a `PlanProposal` for the person to accept or
///   reject in the chat or Plan pane. The plan files aren't touched.
/// - **Direct mode** (the default, for agents outside Pre via `.mcp.json` or similar):
///   `plan_submit` applies the operations at once, stamping `updatedBy: agent:<name>`. Pre's
///   folder watcher reloads the Plan pane.
///
/// Read tools: `plan_summary`, `plan_get_step`, `plan_get_current_state`, `plan_list`.
public final class PlanMCPServer {
    public enum Mode: String, Sendable {
        case propose, direct
    }

    public struct Configuration: Sendable {
        public var workspace: URL
        public var mode: Mode
        public var chatID: String?
        public var agent: String
        /// Optional workspace-relative plan folder override (`--plan-folder <path>`). When `nil`,
        /// `PlanLocation.resolve` reads `.pre/settings.json`, `.pre-plan`, or standard committed
        /// folders (`docs/plan`, `plan`) before falling back to `<mainCheckout>/.pre/plan/`.
        public var planFolder: String?

        public init(workspace: URL, mode: Mode = .direct, chatID: String? = nil, agent: String = "mcp", planFolder: String? = nil) {
            self.workspace = workspace
            self.mode = mode
            self.chatID = chatID
            self.agent = agent
            self.planFolder = planFolder
        }

        /// Parses `pre-mcp` arguments: `--workspace <path>`, `--mode propose|direct`,
        /// `--chat <id>`, `--agent <name>`, `--plan-folder <path>`. The workspace defaults to `currentDirectory`.
        public init(arguments: [String], currentDirectory: URL) throws {
            self.init(workspace: currentDirectory)
            var iterator = arguments.makeIterator()
            while let argument = iterator.next() {
                func value() throws -> String {
                    guard let next = iterator.next() else { throw PlanMCPOperation.DecodeError("\(argument) needs a value.") }
                    return next
                }
                switch argument {
                case "--workspace": workspace = URL(filePath: try value(), directoryHint: .isDirectory, relativeTo: currentDirectory).absoluteURL
                case "--mode":
                    let raw = try value()
                    guard let parsed = Mode(rawValue: raw) else { throw PlanMCPOperation.DecodeError("Unknown mode \(raw).") }
                    mode = parsed
                case "--chat": chatID = try value()
                case "--agent": agent = try value()
                case "--plan-folder": planFolder = try value()
                default: throw PlanMCPOperation.DecodeError("Unknown argument \(argument).")
                }
            }
        }
    }

    public static let serverName = "pre"
    /// Every tool this server serves, in `tools/list` order.
    public static let toolNames = ["plan_summary", "plan_get_step", "plan_get_current_state", "plan_list", "plan_submit"]

    public let configuration: Configuration
    fileprivate var authorizedLocation: ResolvedPlanLocation?
    private let now: () -> Date

    public init(configuration: Configuration, now: @escaping () -> Date = Date.init) {
        self.configuration = configuration
        self.now = now
    }

    /// Answers one JSON-RPC line; `nil` for notifications and blank lines.
    public func handle(line: String) -> Data? {
        MCPStdio(serverName: Self.serverName, serverVersion: "1").handle(line: line, provider: self)
    }

    // MARK: Tools

    public var instructions: String {
        switch configuration.mode {
        case .propose:
            return "Read the project plan with the plan_* tools. plan_submit proposes typed changes that the person accepts or rejects one at a time in Pre. A proposal changes nothing by itself, so use plan_submit in read-only and plan modes too. Never edit the plan's JSON files."
        case .direct:
            return "Read the project plan with the plan_* tools. plan_submit applies typed changes to the plan immediately; never edit the plan's JSON files."
        }
    }

    public var tools: [[String: Any]] {
        let empty: [String: Any] = ["type": "object", "properties": [String: Any]()]
        let submitDescription = configuration.mode == .propose
            ? "Propose changes to the project plan as typed operations. This changes no files and not the plan itself: it only records a proposal that the person accepts or rejects in Pre, so it is meant to be used in read-only and plan modes too. Say in your reply what you proposed."
            : "Apply changes to the project plan as typed operations, in order and all at once (if one fails, none apply)."
        return [
            ["name": "plan_summary", "description": "The plan's goal, intent, steps with status, linked docs and next action.",
             "inputSchema": empty, "annotations": ["readOnlyHint": true]],
            ["name": "plan_get_step", "description": "One step's full detail: instruction, completion check, notes, blockers, linked decisions, docs and log entries with their text.",
             "inputSchema": ["type": "object", "properties": ["id": ["type": "string"]], "required": ["id"]],
             "annotations": ["readOnlyHint": true]],
            ["name": "plan_get_current_state", "description": "The plan's current state summary, next instruction and items that need a human check.",
             "inputSchema": empty, "annotations": ["readOnlyHint": true]],
            ["name": "plan_list", "description": "List one section of the plan with item IDs.",
             "inputSchema": ["type": "object", "properties": [
                "section": ["type": "string", "enum": ["steps", "docs", "decisions", "questions", "log"]],
                "includeArchived": ["type": "boolean"]
             ], "required": ["section"]], "annotations": ["readOnlyHint": true]],
            ["name": "plan_submit", "description": submitDescription,
             "inputSchema": ["type": "object", "properties": [
                "summary": ["type": "string", "description": "One line saying what the change is for."],
                "operations": ["type": "array", "items": PlanMCPOperation.schema, "minItems": 1]
             ], "required": ["operations"]],
             // A proposal only waits for review, so clients needn't ask before sending one.
             "annotations": ["readOnlyHint": configuration.mode == .propose, "destructiveHint": false]]
        ]
    }

    /// Runs one tool and returns its text and whether it failed.
    public func call(_ name: String, arguments: [String: Any]) -> (String, Bool) {
        do {
            switch name {
            case "plan_summary": return (try summary(), false)
            case "plan_get_step": return (try stepDetail(arguments["id"] as? String ?? ""), false)
            case "plan_get_current_state": return (try currentState(), false)
            case "plan_list": return (try list(arguments), false)
            case "plan_submit": return (try submit(arguments), false)
            default: return ("Unknown tool \(name).", true)
            }
        } catch {
            return (error.localizedDescription, true)
        }
    }

    private func loadStore() throws -> PlanStore {
        let store = try PlanStore.open(
            workspace: configuration.workspace,
            configuredFolder: configuration.planFolder
        )
        if let authorizedLocation, store.location != authorizedLocation {
            throw PlanMCPOperation.DecodeError("The plan location changed. Request access again.")
        }
        try store.reload()
        return store
    }

    private func document() throws -> PlanDocument {
        guard let document = try loadStore().document else {
            throw PlanMCPOperation.DecodeError("This workspace has no plan yet. The person can create one with New Plan in Pre's Plan pane.")
        }
        return document
    }

    private func summary() throws -> String {
        let doc = try document()
        var text = doc.summaryText
        let counts = [("decisions", doc.activeDecisions.count), ("open questions", doc.activeOpenQuestions.count),
                      ("log entries", doc.activeLogEntries.count)]
            .filter { $0.1 > 0 }.map { "\($0.1) \($0.0)" }
        if !counts.isEmpty { text += "\n\nAlso: " + counts.joined(separator: ", ") + " (see plan_list)." }
        return text
    }

    private func stepDetail(_ id: String) throws -> String {
        let doc = try document()
        guard let step = doc.step(id: id), var text = doc.stepDetailText(forStepID: id) else {
            throw PlanStoreError.itemNotFound(.step(id))
        }
        text += "\n\nStatus: \(step.status.rawValue), priority: \(step.priority.rawValue)\(step.archived ? ", archived" : "")"
        let log = doc.logEntries(forStep: id)
        if !log.isEmpty {
            text += "\n\nLog entries:\n" + log.map { entry in
                let heading = "- \(entry.id) \(entry.date ?? "") \(entry.title)"
                let body = entry.body.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !body.isEmpty else { return heading }
                return heading + "\n" + body.split(separator: "\n", omittingEmptySubsequences: false).map { "  \($0)" }.joined(separator: "\n")
            }.joined(separator: "\n")
        }
        return text
    }

    private func currentState() throws -> String {
        let state = try document().currentState
        var lines = ["Summary:\n\(state.summary)", "Next:\n\(state.next)"]
        if !state.needsHumanCheck.isEmpty {
            lines.append("Needs human check:\n" + state.needsHumanCheck.map { "- \($0)" }.joined(separator: "\n"))
        }
        return lines.joined(separator: "\n\n")
    }

    private func list(_ arguments: [String: Any]) throws -> String {
        let doc = try document()
        let archived = arguments["includeArchived"] as? Bool ?? false
        func keep(_ isArchived: Bool) -> Bool { archived || !isArchived }
        let lines: [String]
        switch arguments["section"] as? String {
        case "steps":
            lines = doc.steps.filter { keep($0.archived) }.map { "- \($0.id) [\($0.status.rawValue)] \($0.title)" }
        case "docs":
            lines = doc.docs.filter { keep($0.archived) }.map { "- \($0.id): \($0.path)\($0.note.isEmpty ? "" : " — \($0.note)")" }
        case "decisions":
            lines = doc.decisions.filter { keep($0.archived) }.map { "- \($0.id) [\($0.status.rawValue)] \($0.title)" }
        case "questions":
            lines = doc.openQuestions.filter { keep($0.archived) }.map { "- \($0.id): \($0.question)" }
        case "log":
            lines = doc.logEntries.filter { keep($0.archived) }.map { "- \($0.id) \($0.date ?? "") \($0.title)" }
        default:
            throw PlanMCPOperation.DecodeError("section must be steps, docs, decisions, questions or log.")
        }
        return lines.isEmpty ? "(none)" : lines.joined(separator: "\n")
    }

    private func submit(_ arguments: [String: Any]) throws -> String {
        guard let raw = arguments["operations"] as? [[String: Any]], !raw.isEmpty else {
            throw PlanMCPOperation.DecodeError("operations must be a non-empty array of operation objects.")
        }
        let operations = try raw.enumerated().map { index, object in
            do { return try PlanMCPOperation.decode(object) } catch {
                throw PlanMCPOperation.DecodeError("Operation \(index + 1): \(error.localizedDescription)")
            }
        }
        let summary = (arguments["summary"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let store = try loadStore()
        guard let document = store.document else {
            throw PlanMCPOperation.DecodeError("This workspace has no plan yet. The person can create one with New Plan in Pre's Plan pane.")
        }
        let proposal = try PlanProposal.make(operations: operations, summary: summary, chatID: configuration.chatID,
                                             agent: configuration.agent, document: document, at: now())
        let lines = proposal.items.map { "- \($0.operation.proposalDescription)" }.joined(separator: "\n")
        switch configuration.mode {
        case .propose:
            try PlanProposalStore(workspace: configuration.workspace, planLocation: store.location).save(proposal)
            return "Proposed \(proposal.items.count) operation(s) as \(proposal.id); the person will accept or reject each in Pre:\n\(lines)"
        case .direct:
            try store.apply(proposal.items.map(\.operation), label: summary.isEmpty ? nil : summary,
                            actor: proposal.actor, at: now())
            return "Applied \(proposal.items.count) operation(s):\n\(lines)"
        }
    }

}

extension PlanMCPServer: MCPToolProvider {}

/// How a Pre chat starts `pre-mcp` in propose mode, in each provider's MCP config shape.
public struct PlanMCPLaunch: Equatable, Sendable {
    public var executable: String
    public var workspace: URL
    public var chatID: String
    public var agent: String

    public init(executable: String, workspace: URL, chatID: String, agent: String) {
        self.executable = executable
        self.workspace = workspace
        self.chatID = chatID
        self.agent = agent
    }

    public var arguments: [String] {
        ["--workspace", workspace.path, "--mode", PlanMCPServer.Mode.propose.rawValue, "--chat", chatID, "--agent", agent]
    }

    /// `claude --mcp-config <json>`.
    public var claudeConfigJSON: String {
        let object: [String: Any] = ["mcpServers": [PlanMCPServer.serverName: ["type": "stdio", "command": executable, "args": arguments]]]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// Claude tool names are `mcp__<server>__<tool>`; allowing the server allows all its tools.
    public static var claudeAllowedTool: String { "mcp__\(PlanMCPServer.serverName)" }

    /// Dotted overrides for Codex `thread/start` / `thread/resume` `config` (the `-c` form).
    public var codexConfig: [String: Any] {
        ["mcp_servers.\(PlanMCPServer.serverName).command": executable,
         "mcp_servers.\(PlanMCPServer.serverName).args": arguments]
    }

    /// One entry of ACP `session/new` / `session/resume` `mcpServers`.
    public var acpServer: [String: Any] {
        ["name": PlanMCPServer.serverName, "command": executable, "args": arguments, "env": [[String: Any]]()]
    }
}

/// One authorized remote chat. The client chooses the local workspace, agent and chat link.
/// Renew access if the plan location changes. JSON-RPC IDs are scoped to this helper session.
@MainActor
public final class RemotePlanSession {
    private let server: PlanMCPServer
    private var submissions: [Data: (request: Data, reply: Data)] = [:]

    public init(workspace: URL, chatID: String, agent: String, planFolder: String? = nil) throws {
        let store = try PlanStore.open(workspace: workspace, configuredFolder: planFolder)
        try store.reload()
        guard let location = store.location, store.document != nil else { throw PlanStoreError.noPlan }
        server = PlanMCPServer(configuration: .init(workspace: workspace, mode: .propose,
                                                   chatID: chatID, agent: agent, planFolder: planFolder))
        server.authorizedLocation = location
    }

    /// Pass the returned UUID as PRE_PLAN_SESSION only to this chat's pre-server mcp.
    public func grant(on connection: HostConnection) async throws -> UUID {
        try await connection.grantPlanAccess { [self] line in handle(line) }
    }

    func handle(_ line: String) -> Data? {
        guard let message = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let id = message["id"], !(id is NSNull) else { return nil }
        guard message["method"] as? String == "tools/call",
              let params = message["params"] as? [String: Any],
              params["name"] as? String == "plan_submit" else { return server.handle(line: line) }
        guard let key = MCPStdio.encode(["id": id]), let request = MCPStdio.encode(params) else { return nil }
        if let prior = submissions[key] { return prior.request == request ? prior.reply : nil }
        guard let reply = server.handle(line: line) else { return nil }
        submissions[key] = (request, reply)
        return reply
    }
}
