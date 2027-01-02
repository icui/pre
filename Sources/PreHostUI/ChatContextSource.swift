import EditorCore
import Foundation
import PreHostClient
import PreWorkspaceUI

/// A window whose panes and results can be attached to its chats. What is offered, how it is captured
/// and its limits are shared; each app supplies its editors, terminals and file access.
@MainActor
public protocol ChatContextSource: RemoteChatCoordinator {
    var git: GitWorkspace? { get }
    var gitService: (any GitService)? { get }
    var branchChangesContext: BranchChangesContext { get }
    var chatBranchChanges: BranchChangesState { get }
    var hostChanges: HostBranchChanges { get }
    var taskRuns: TaskRuns { get }
    var tasksCatalog: TasksCatalog { get }
    var problems: WindowProblems { get }
    /// Listed with Problems, such as a malformed `tasks.json`.
    var configurationProblems: [String] { get }
    var terminals: TerminalSessions { get }
    var terminalHistory: [TerminalHistory] { get }
    var historyViewState: HistoryViewState { get }
    var pastChats: [ChatSession] { get }
    var chatFind: FindInFilesState { get }
    var chatGuide: GuideLibrary { get }
    var referenceFolders: [URL] { get }
    var intelligenceProvider: any InterfaceIntelligenceProvider { get }
    var intelligenceAvailability: InterfaceModelAvailability { get }
    /// The text last selected in an editor, terminal or task output.
    var lastChatSelection: ChatAttachment? { get }
    var focusedEditorURL: URL? { get }
    var chatReviewComments: [ChatReviewCommentContext] { get }

    func entry(id: SmartEntry.ID) -> SmartEntry?
    func configuredTask(for id: SmartEntry.ID) -> TaskDefinition?
    func hostFile(shownBy entry: SmartEntry) -> (file: SmartEntry.HostFile, mode: FileViewMode)?
    /// A path the agent can use: relative to the main folder when inside it.
    func chatPath(for url: URL) -> String
    func chatFileMode(_ entry: SmartEntry) -> FileViewMode
    /// The selection in the entry's open editor. Without `includeText`, only its label.
    func editorSelectionContext(_ entry: SmartEntry, includeText: Bool) -> ChatAttachment?
    /// A file's text as edited here, or an image. Tells the person and returns nil when it can't be read.
    func loadFileContext(_ url: URL) async -> ChatAttachment?
    func selectedOutput(_ id: SmartEntry.ID) -> String?
    /// What an open terminal or a task run has printed, or nil when that isn't loaded here.
    func liveOutput(_ id: SmartEntry.ID) -> String?
    func reportContextProblem(_ problem: String)
    /// Entries only one app shows.
    func otherChatSuggestion(_ entry: SmartEntry) -> ChatSuggestion?
    /// Files ranked for the unsent message, best first.
    func rankedContextFiles(for draft: String) async -> [URL]
}

public struct ChatReviewCommentContext: Identifiable {
    public let id: String
    let title: String
    let help: String
    let attachment: () -> ChatAttachment

    public init(id: String, title: String, help: String, attachment: @escaping () -> ChatAttachment) {
        self.id = id
        self.title = title
        self.help = help
        self.attachment = attachment
    }
}

public extension ChatContextSource {
    var referenceFolders: [URL] { [] }
    var chatReviewComments: [ChatReviewCommentContext] { [] }
    func otherChatSuggestion(_ entry: SmartEntry) -> ChatSuggestion? { nil }

    var contextProblemCount: Int { problems.totalCount + configurationProblems.count }

    // MARK: Where a snapshot comes from

    /// This device, the branch and commit checked out here, and what a host wouldn't have of `url`.
    func localOrigin(of url: URL? = nil, hasUnsavedEdits: Bool = false) -> String {
        var parts = [Self.device]
        if let git, url.map({ FileNode.relativePath(of: $0, from: git.root) != nil }) ?? true {
            parts.append("branch " + git.status.branch + (git.head.map { " at " + $0.shortHash } ?? ""))
            if let url, git.change(for: url) != nil { parts.append("uncommitted changes") }
        }
        if hasUnsavedEdits { parts.append("unsaved edits") }
        return Self.origin(parts)
    }

    func hostOrigin(_ name: String, branch: String?, detail: String? = nil) -> String {
        Self.origin([name, branch.map { "branch " + $0 }, detail].compactMap { $0 })
    }

    /// A chat reply's edits: where that chat works. The files may have changed since, so it gives no capture time.
    func runOrigin(_ session: ChatSession) -> String {
        let place = session.place.flatMap { $0.host.hostID == nil ? nil : $0 }
        return Self.origin([place?.host.displayName ?? Self.device, place?.branch.map { "branch " + $0 },
                            "edits from a reply in “\(session.title)”"].compactMap { $0 }, verb: "attached")
    }

    private static var device: String {
        #if os(macOS)
        "Mac"
        #else
        "iPad"
        #endif
    }

    private static func origin(_ parts: [String], verb: String = "captured") -> String {
        (parts + [verb + " " + Date().formatted(.iso8601)]).joined(separator: " · ")
    }

    func hostProfile(_ id: UUID) -> ExecutionHostProfile? { chatHosts?.list.hosts.first { $0.id == id } }

    /// Where a terminal's or task's output was printed. Nil for a plain local one's own title to say.
    func outputOrigin(_ id: SmartEntry.ID) -> String {
        if let run = taskRuns.run(id), run.host.hostID != nil {
            return hostOrigin(run.host.displayName, branch: run.branch,
                              detail: run.baselineSnapshot.map { "snapshot " + $0.value.prefix(7) })
        }
        if let host = terminals.session(id)?.host { return hostOrigin(host.hostName, branch: host.branch) }
        if let history = terminalHistory.first(where: { $0.id == id }), let name = history.hostName {
            return hostOrigin(name, branch: history.hostBranch)
        }
        return localOrigin()
    }
}
