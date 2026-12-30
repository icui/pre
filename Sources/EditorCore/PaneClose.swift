import Foundation

/// What closing a pane (its × button or ⌘W) does to the entry it shows. Closing ends or
/// resets what is behind the pane; − (Minimize to Sidebar) is the way to put a pane away
/// unchanged. Running work asks first.
public enum PaneCloseAction: Equatable, Sendable {
    /// Nothing behind the pane to end or reset (a recent file, a past chat, a launcher).
    case closePane
    /// Unsaved work only this pane shows (a file, the task editor's drafts): Save, Discard or Cancel.
    case saveOrDiscard
    /// A persistent pane (folder, Changes, Find, Settings …): close it and reset its state.
    case reset
    /// A live terminal ends and becomes a past terminal.
    case endTerminal(confirm: Bool)
    /// An active chat stops and becomes a past chat.
    case finishChat(confirm: Bool)
    /// A configured task stops and its output and problems clear; the entry stays.
    case resetTask(confirm: Bool)
    /// An ad-hoc task run stops and its entry goes away.
    case endTaskRun(confirm: Bool)

    public struct Context: Equatable, Sendable {
        /// The entry has unsaved work (a file buffer, task drafts).
        public var isUnsaved = false
        /// Something is running: a command in the terminal, a reply, a task process.
        public var isBusy = false
        /// A terminal or chat session is behind the entry (not a past one), or a task has a run.
        public var isLive = false

        public init(isUnsaved: Bool = false, isBusy: Bool = false, isLive: Bool = false) {
            self.isUnsaved = isUnsaved
            self.isBusy = isBusy
            self.isLive = isLive
        }
    }

    public static func `for`(_ entry: SmartEntry, _ context: Context) -> PaneCloseAction {
        if context.isUnsaved { return .saveOrDiscard }
        if entry.id == SmartEntry.terminalLauncherID || entry.id == SmartEntry.chatLauncherID { return .closePane }
        switch entry.kind {
        case .terminal:
            return context.isLive ? .endTerminal(confirm: context.isBusy) : .closePane
        case .chat:
            return context.isLive ? .finishChat(confirm: context.isBusy) : .closePane
        case .build:
            guard context.isLive else { return .closePane }
            return SmartEntry.isConfiguredTaskID(entry.id) ? .resetTask(confirm: context.isBusy)
                : .endTaskRun(confirm: context.isBusy)
        case .home, .mainFolder, .referenceFolder, .changes, .worktrees, .github, .tasksEditor,
             .problems, .settings, .help, .find, .history, .plan:
            return .reset
        case .file, .folder, .diff, .commit, .recentlyClosed, .popupLauncher:
            return .closePane
        }
    }
}
