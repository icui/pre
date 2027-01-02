import Combine
import Foundation
import PreAgents
import PreCore

/// A chat turn running on a host, saved with the chat so its reply can be picked up again where
/// this device left off.
public struct HostChatRun: Codable, Equatable, Sendable {
    public let record: HostTaskRecord
    /// The last event the saved transcript includes.
    public var cursor: Int
    /// The plan access its agent was started with, granted again when the reply is picked up.
    public let planSession: UUID?

    public init(record: HostTaskRecord, cursor: Int = 0, planSession: UUID? = nil) {
        self.record = record
        self.cursor = cursor
        self.planSession = planSession
    }
}

/// This device's end of one chat turn on a host. The turn goes on there without it; attaching again
/// continues after the last event, so nothing is sent or shown twice.
@MainActor
public final class RemoteChat {
    /// What became of a message typed mid-reply.
    public enum Steered: Sendable { case taken, refused, unknown }

    public let run: RemoteTask
    /// The reply. Ends when the turn does, or when the host no longer has it.
    public let events: AsyncStream<AgentEvent>
    public let account: AgentAccountBinding
    /// Something the person should know that isn't part of the reply.
    public var onNotice: ((String) -> Void)?
    /// Connected, or connected again.
    public var onConnect: ((HostConnection) -> Void)?
    public var onStateChange: (() -> Void)?

    private let output: AsyncStream<AgentEvent>.Continuation
    /// The cursor after each event that's still in `events`.
    private var cursors: [Int] = []
    private var approvals: [String: AgentApprovalRequest]
    private var questions: [String: AgentUserInputRequest]
    /// Answers whose connection closed before the host confirmed them, by operation.
    private var unconfirmed: [UUID: AgentEvent] = [:]
    /// The agent session the host reported last, which answers to questions name.
    private var session: String?
    private var saidHowItEnded = false
    private var isFinished = false

    private var hostName: String { run.record.hostName }

    /// `approvals` and `questions` are those that waited when the chat was saved.
    public init(_ run: RemoteTask, account: AgentAccountBinding, session: String? = nil, approvals: [AgentApprovalRequest] = [],
                questions: [AgentUserInputRequest] = []) {
        self.run = run
        self.account = account
        self.session = session
        self.approvals = Dictionary(approvals.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        self.questions = Dictionary(questions.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        (events, output) = AsyncStream.makeStream(of: AgentEvent.self)
        run.onEvent = { [weak self] in self?.receive($0) }
        run.onStateChange = { [weak self] in self?.stateChanged() }
        run.onConnect = { [weak self] in self?.connected($0, $1) }
    }

    // MARK: Starting

    /// Start `turn` in a branch's worktree. A lost reply is looked up, never sent again.
    public static func start(_ turn: HostChatTurn, in worktree: Worktree, path: String, account: AgentAccountBinding,
                             host: ExecutionHostProfile, over connection: HostConnection) async throws -> HostTaskRecord {
        guard case .run(let info) = try await connection.performOnce(.startChat(worktree: worktree, account: account,
                                                                                turn: JSONEncoder().encode(turn))),
              let instance = connection.info?.instance else { throw HostConnectionError.unexpected("startChat") }
        return HostTaskRecord(hostID: host.id, hostName: host.name, instance: instance, run: info.run,
                              worktreePath: info.worktreePath ?? path, label: "Chat", command: "")
    }

    /// Send the images attached to `message`, for a turn or a message typed mid-reply.
    public static func upload(_ message: ChatDraft, over connection: HostConnection) async throws -> [HostChatTurn.Image] {
        var images: [HostChatTurn.Image] = []
        for attachment in message.attachments {
            guard let data = ChatImages.payloads(in: [attachment]).first?.data else { continue }
            let transfer = UUID()
            for start in stride(from: 0, to: data.count, by: ServerProtocol.maxChunk) {
                let chunk = data.subdata(in: start..<min(start + ServerProtocol.maxChunk, data.count))
                _ = try await connection.performOnce(.upload(transfer: transfer, chunk: chunk))
            }
            images.append(.init(attachment: attachment.id, transfer: transfer, size: data.count))
        }
        return images
    }

    // MARK: Following

    /// The cursor to save once the event just taken from `events` is in the transcript.
    public func takeCursor() -> Int { cursors.isEmpty ? run.cursor : cursors.removeFirst() }

    private func yield(_ event: AgentEvent) {
        guard !isFinished else { return }
        cursors.append(run.cursor)
        output.yield(event)
    }

    /// Release the stream consumer while the host continues the run.
    public func detach() {
        run.detach()
        finish()
    }

    private func finish() {
        isFinished = true
        output.finish()
    }

    private func receive(_ event: ExecutionEvent) {
        switch event {
        case .agent(let data):
            guard let event = try? JSONDecoder().decode(AgentEvent.self, from: data) else { return }
            switch event {
            case .sessionStarted(let id, _, _): session = id
            case .approvalRequested(let request): approvals[request.id] = request
            case .approvalResolved(let id): approvals[id] = nil
            case .userInputRequested(let request): questions[request.id] = request
            case .userInputResolved(let id): questions[id] = nil
            case .turnCompleted, .failed, .cancelled: saidHowItEnded = true
            default: break
            }
            yield(event)
        case .finished(let outcome):
            if !saidHowItEnded, outcome != .exited(0) {
                yield(outcome == .cancelled ? .cancelled(message: nil)
                      : .failed(kind: .processFailed, message: "The agent on \(hostName) ended without finishing its reply."))
            }
            finish()
        case .output, .pty: break
        }
    }

    private func stateChanged() {
        if case .lost(let reason) = run.state {
            yield(.failed(kind: .other, message: reason + " Anything it said after this is lost."))
            finish()
        } else if run.isHostRemoved, case .stopped(let reason) = run.state {
            yield(.failed(kind: .other, message: reason + " The reply may go on there."))
            finish()
        }
        onStateChange?()
    }

    private func connected(_ connection: HostConnection, _ info: RunInfo) {
        if info.gap { onNotice?("Part of this reply is missing: \(hostName) keeps only its latest output.") }
        // The host says which approvals still wait. Anything else is over.
        let waiting = info.approvals.filter { $0.isValid(for: account, sessionID: nil) }
        for id in approvals.keys.sorted() where !waiting.contains(where: { $0.id == id }) {
            approvals[id] = nil
            yield(.approvalResolved(id: id))
        }
        for approval in waiting where approvals[approval.id] == nil {
            let request = AgentApprovalRequest(id: approval.id, kind: .tool, toolName: "a tool", summary: approval.summary,
                                               detail: approval.detail, account: approval.account, sessionID: approval.sessionID)
            approvals[approval.id] = request
            yield(.approvalRequested(request))
        }
        // The same for questions: an answer given just before Pre quit may never have arrived.
        let asked = info.questions.compactMap { try? JSONDecoder().decode(AgentUserInputRequest.self, from: $0) }
        for id in questions.keys.sorted() where !asked.contains(where: { $0.id == id }) {
            questions[id] = nil
            yield(.userInputResolved(id: id))
        }
        for request in asked where questions[request.id] == nil {
            questions[request.id] = request
            yield(.userInputRequested(request))
        }
        let answers = unconfirmed
        unconfirmed = [:]
        for (operation, question) in answers {
            connection.post(.lookup(operation: operation)) { [weak self] reply in
                guard let self else { return }
                switch reply {
                case .success(.unknown): ask(again: question)
                case .success: break
                case .failure: unconfirmed[operation] = question
                }
            }
        }
        onConnect?(connection)
    }

    /// An answer that never reached the host: it still waits, so the person is asked again.
    private func ask(again question: AgentEvent) {
        switch question {
        case .approvalRequested(let request) where approvals[request.id] != nil: yield(question)
        case .userInputRequested(let request) where questions[request.id] != nil: yield(question)
        default: break
        }
    }

    // MARK: Answers

    /// Let `control` answer this turn. An answer names the session and account it's meant for.
    public func attach(to control: ChatTurnControl) {
        control.onAnswer { [weak self] id, decision in
            MainActor.assumeIsolated {
                guard let self, let request = self.approvals[id] else { return false }
                return self.send(.approval(id: id, decision: decision, session: request.sessionID, account: self.account),
                                 answering: .approvalRequested(request))
            }
        }
        control.onUserInput { [weak self] id, response in
            MainActor.assumeIsolated {
                guard let self, let request = self.questions[id] else { return false }
                return self.send(.userInput(id: id, response: response, session: self.session, account: self.account),
                                 answering: .userInputRequested(request))
            }
        }
    }

    private func send(_ input: HostChatInput, answering question: AgentEvent) -> Bool {
        guard let connection = run.connection, let data = try? JSONEncoder().encode(input) else { return false }
        let operation = UUID()
        connection.post(.chatInput(run: run.record.run.id, input: data), operationID: operation) { [weak self] reply in
            guard let self else { return }
            switch reply {
            case .success(.failure): onNotice?("\(hostName) no longer waited for that answer, so it wasn’t used.")
            case .success: break
            case .failure: unconfirmed[operation] = question
            }
        }
        return true
    }

    /// Send a message into the running reply. `unknown` when the connection closed first: it isn't
    /// sent again, as the host may have it.
    public func steer(_ message: ChatDraft, help: HelpPassage?, folder: URL, workspace: URL) async -> Steered {
        guard let connection = run.connection else { return .refused }
        do {
            let images = try await Self.upload(message, over: connection)
            let input = try JSONEncoder().encode(HostChatInput.steer(message.forHost(folder: folder, workspace: workspace), help: help, images: images))
            do {
                _ = try await connection.call(.chatInput(run: run.record.run.id, input: input))
                return .taken
            } catch HostConnectionError.failure { return .refused } catch { return .unknown }
        } catch { return .refused }
    }
}

public extension AgentEvent {
    /// This event with advice that fits a CLI on `host`, run as `command` there under `profile`.
    func advising(_ provider: AgentProvider, on host: String, platform: ServerPlatform?, command: String,
                  profile: HostAgentProfile?) -> AgentEvent {
        guard case .failed(let kind, _) = self else { return self }
        let name = provider.descriptor.displayName
        switch kind {
        case .missingExecutable:
            return .failed(kind: kind, message: provider.descriptor.missingExecutableMessage(command, on: host))
        case .missingLogin:
            // As written in the profile: a leading ~ means the host's home.
            let folder = profile?.environment(for: provider.rawValue, home: "~").filter { ["CLAUDE_CONFIG_DIR", "CODEX_HOME"].contains($0.key) } ?? [:]
            var signIn = provider.signInCommand
            signIn.insert(contentsOf: profile?.arguments(for: provider.rawValue, home: "~") ?? [], at: min(2, signIn.count))
            let line = (folder.map { "\($0.key)=\($0.value)" } + signIn).joined(separator: " ")
            // On a Mac, Claude Code and Antigravity keep it in the login keychain, locked for anything
            // started over SSH. Codex keeps it in a file.
            // Terminals Pre opens there share Pre Server's session, so unlocking in one works for chats.
            if provider != .codex, platform?.os == "Darwin" {
                return .failed(kind: kind, message: """
                \(name) couldn’t use its sign-in on \(host). On a Mac it’s kept in the Keychain, which is locked for remote connections.

                1. Open a terminal on \(host) in Pre. Unlocking from another SSH app doesn’t help.
                2. Run `security unlock-keychain ~/Library/Keychains/login.keychain-db` and enter that Mac’s login password.
                3. If you’ve never signed in there, or it still fails, also run `\(line)`.
                4. Send your message again.
                """)
            }
            return .failed(kind: kind, message: "\(name) isn’t signed in on \(host). Run `\(line)` in a terminal there, then send your message again.")
        default: return self
        }
    }
}
