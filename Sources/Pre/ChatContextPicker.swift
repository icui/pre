import EditorCore
import SwiftUI

private extension TerminalHistory {
    var contextTitle: String {
        let folder = directory.lastPathComponent
        let subject = title + " · " + folder
        return subject + " · " + closed.formatted(date: .abbreviated, time: .standard)
    }
}

extension WorkspaceWindowModel {
    var chatOutputEntries: [SmartEntry] {
        terminals.entries + taskRuns.entries + terminalHistory.map(\.entry)
    }

    /// Text selected in a terminal or task view: a selection pill titled with the view's
    /// name and a very short preview, like `zsh · “swift bui…”`.
    func outputSelectionChatContext(_ entry: SmartEntry, text: String) -> ChatAttachment? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return ChatAttachment(kind: .selection, title: entry.title + " · " + ChatAttachment.preview(of: trimmed),
                              text: ChatAttachment.bounded(trimmed))
    }

    /// The live selection in a terminal or task view, if any.
    func outputSelectionChatContext(_ entry: SmartEntry) -> ChatAttachment? {
        guard let text = (terminalControllers[entry.id] ?? taskControllers[entry.id])?.view.selectedText else { return nil }
        return outputSelectionChatContext(entry, text: text)
    }

    func outputChatContext(_ entry: SmartEntry) -> ChatAttachment? {
        var title = entry.title
        let output: String
        if let controller = terminalControllers[entry.id] ?? taskControllers[entry.id] {
            output = String(decoding: controller.view.getTerminal().getBufferAsData(), as: UTF8.self)
        } else if let history = terminalHistory.first(where: { $0.id == entry.id }) {
            title = history.contextTitle
            output = history.output
        } else {
            return nil
        }
        let isBuild = taskRuns.run(entry.id) != nil
        return ChatAttachment(kind: isBuild ? .build : .terminal,
                              title: (isBuild ? "Build · " : "Terminal · ") + title,
                              text: String(output.trimmingCharacters(in: .newlines).suffix(ChatAttachment.textLimit)))
    }

    /// Bounded summary + diff of uncommitted Git changes, or nil when clean.
    func gitChangesChatContext() async -> ChatAttachment? {
        guard let git, !git.status.changes.isEmpty else { return nil }
        let changes = git.status.changes
        let branch = git.status.branch
        let hasHead = git.head != nil
        let summaryLines = changes.prefix(30).map { "[\($0.index)\($0.worktree)] \($0.path)" }
        let diffArgs = hasHead
            ? ["diff", "HEAD", "--no-ext-diff", "--unified=1"]
            : ["diff", "--cached", "--no-ext-diff", "--unified=1"]
        let diffOutput = await gitCommand(diffArgs, at: git.root)
        let budgetedDiff = CommitDiffBudgeter.budget(diffOutput.stdoutText, maxTotalChars: 6000)
        var text = "Branch: \(branch)\nChanged files (\(changes.count)):\n" + summaryLines.joined(separator: "\n")
        if changes.count > summaryLines.count {
            text += "\n[\(changes.count - summaryLines.count) more file paths omitted]"
        }
        text += "\n\nSnapshot captured when attached. Diff excerpt may omit files or hunks. Untracked file contents are not included; binary changes have no text diff."
        if !hasHead { text += " Before the first commit, the diff includes staged changes only." }
        if !diffOutput.outcome.isSuccess { text += "\nDiff unavailable: " + diffOutput.stderrText }
        if !budgetedDiff.isEmpty {
            text += "\n\nDiff:\n" + budgetedDiff
        }
        return ChatAttachment(
            kind: .changes,
            title: "Uncommitted Changes (\(changes.count))",
            text: ChatAttachment.bounded(text)
        )
    }
}

enum AddToChatTarget {
    /// Attach straight to this chat; nil opens a new draft.
    case chat(SmartEntry.ID?)
    case choose([ChatSession], offerNew: Bool)
}

struct AddToChatAction: View {
    let window: WorkspaceWindowModel
    var title = "Add to Chat"
    /// When set, shows only this symbol (the title stays as the accessibility label and tooltip).
    var systemImage: String? = nil
    let attachment: @MainActor () async -> ChatAttachment?

    var body: some View {
        if let systemImage {
            // Always a plain Button so callers' button styles (hit area, hover) apply;
            // when a choice is needed, choose from a menu at the pointer.
            Button {
                switch window.addToChatTarget {
                case .chat(let id):
                    attach(to: id)
                case .choose(let chats, let offerNew):
                    let menu = NSMenu()
                    for chat in chats {
                        menu.addItem(ActionMenuItem(chat.title) { attach(to: chat.id) })
                    }
                    if offerNew {
                        menu.addItem(.separator())
                        menu.addItem(ActionMenuItem("New Chat") { attach(to: nil) })
                    }
                    menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
                }
            } label: {
                Label(title, systemImage: systemImage).labelStyle(.iconOnly)
            }
        } else {
            switch window.addToChatTarget {
            case .chat(let id):
                Button(title) { attach(to: id) }
            case .choose(let chats, let offerNew):
                Menu {
                    ForEach(chats) { chat in
                        Button(chat.title) { attach(to: chat.id) }
                    }
                    if offerNew {
                        Divider()
                        Button("New Chat") { attach(to: nil) }
                    }
                } label: {
                    Text(title)
                }
            }
        }
    }

    private func attach(to id: SmartEntry.ID?) {
        Task { @MainActor in
            if let attachment = await attachment() { window.addChatContext(attachment, to: id) }
        }
    }
}

@MainActor
private final class PickerState: ObservableObject {
    @Published var files: [QuickOpenFile] = []
    @Published var query = ""
    @Published var loading = true
    @Published var historyExpanded = false
    @Published var reviewCommentsExpanded = false
    @Published var suggestions: [ChatContextSuggestion] = []
    @Published var isSuggesting = false
    /// Files ranked for the draft by words in their paths and declared names (empty without a draft).
    @Published var draftFileURLs: [URL] = []
}

private struct ContextCandidateAction {
    let candidate: ChatContextCandidate
    let perform: () -> Void
}

struct ChatContextPicker: View {
    let window: WorkspaceWindowModel
    let chatID: SmartEntry.ID
    let draft: String
    let pick: (ChatAttachment) -> Void
    let pickSkill: (AgentSkill) -> Void
    @StateObject private var state = PickerState()

    private var matchingSkills: [AgentSkill] {
        guard let session = window.chats.session(chatID) else { return [] }
        let pinned = Set(session.pinnedSkills.map { $0.lowercased() })
        return AgentSkill.matching(state.query,
                                   in: window.skillCatalog.skills(for: session.provider).filter { !pinned.contains($0.key) })
    }

    private var exactFile: QuickOpenFile? {
        QuickOpenFile.exact(state.query, roots: [window.mainFolder].compactMap { $0 } + window.folders.references)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search files and skills", text: $state.query)
                .paneTextField()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 7) {
                    if state.query.isEmpty {
                        suggestedSection
                    }
                    let skills = matchingSkills
                    if !skills.isEmpty {
                        Text("Skills")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(skills) { skill in
                            Button {
                                pickSkill(skill)
                            } label: {
                                Label(skill.name, systemImage: "sparkles")
                            }
                            .help(skill.description.isEmpty ? "Attach \(skill.name) skill" : skill.description)
                        }
                        Divider()
                    }
                    if state.query.isEmpty {
                        if let selection = window.lastChatSelection {
                            Button("Selection · " + selection.title) { pick(selection) }
                        }
                        if !window.findViewState.results.isEmpty {
                            Button("Current Find Results") {
                                if let attachment = window.findChatContext() { pick(attachment) }
                            }
                        }
                        if window.problemCount > 0 {
                            Button("Current Problems") {
                                if let attachment = window.problemsChatContext() { pick(attachment) }
                            }
                        }
                        if let git = window.git, !git.status.changes.isEmpty {
                            Button("Uncommitted Git Changes (\(git.status.changes.count))") {
                                Task {
                                    if let attachment = await window.gitChangesChatContext() { pick(attachment) }
                                }
                            }
                        }
                        if !window.gitHub.reviewThreads.isEmpty {
                            ClickableDisclosureGroup("PR Review Comments (\(window.gitHub.reviewThreads.count))", isExpanded: $state.reviewCommentsExpanded) {
                                ForEach(window.gitHub.reviewThreads) { thread in
                                    Button("\(thread.locationLabel) · \(thread.rootComment?.author ?? "comment")") {
                                        pick(window.reviewCommentChatContext(thread))
                                    }
                                    .help(thread.rootComment?.body ?? "")
                                }
                            }
                        }
                        ForEach(window.terminals.entries + window.taskRuns.entries) { entry in
                            Button((window.taskRuns.run(entry.id) == nil ? "Terminal · " : "Build · ") + entry.title) {
                                if let attachment = window.outputChatContext(entry) { pick(attachment) }
                            }
                        }
                        if !window.terminalHistory.isEmpty {
                            ClickableDisclosureGroup("Terminal History (\(window.terminalHistory.count))", isExpanded: $state.historyExpanded) {
                                ForEach(window.terminalHistory) { record in
                                    Button(record.contextTitle) {
                                        if let attachment = window.outputChatContext(record.entry) { pick(attachment) }
                                    }
                                }
                            }
                        }
                        if let session = window.chats.session(chatID) {
                            ForEach(session.messages.reversed()) { message in
                                ForEach(message.attachments) { attachment in
                                    Button("Use Again · " + attachment.title) { pick(attachment) }
                                        .help(String(message.text.prefix(100)))
                                }
                            }
                        }
                        Divider()
                    }
                    let exact = exactFile
                    let matches = (exact.map { [$0] } ?? []) + state.files.filter { file in
                        (state.query.isEmpty || file.path.localizedCaseInsensitiveContains(state.query))
                            && !(file.path == exact?.path && file.root == exact?.root)
                    }
                    if state.loading {
                        ProgressView().controlSize(.small)
                    } else if matches.isEmpty && skills.isEmpty {
                        Text("No matching files or skills").foregroundStyle(.secondary)
                    }
                    ForEach(matches.prefix(100), id: \.url) { file in
                        Button(window.folders.references.isEmpty || file.path.hasPrefix("/") ? file.path : file.root.lastPathComponent + "/" + file.path) {
                            if let attachment = window.fileChatContext(file.url) { pick(attachment) }
                        }
                    }
                }
                .buttonStyle(.link)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .frame(width: 320, height: 300)
        .task {
            let roots = [window.mainFolder].compactMap { $0 } + window.folders.references
            let scan = Task.detached(priority: .utility) {
                QuickOpenFile.collect(roots).sorted { $0.path < $1.path }
            }
            state.files = await withTaskCancellationHandler { await scan.value } onCancel: { scan.cancel() }
            state.loading = false
            let trimmedDraft = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedDraft.isEmpty, window.intelligenceAvailability.isAvailable {
                let env = await AppEnvironmentStore.shared.environment()
                let gitPath = ShellEnvironment.resolveExecutable(named: "git", in: env)?.path ?? "/usr/bin/git"
                state.draftFileURLs = await WorkspaceNameIndex.shared.rankedFiles(
                    for: trimmedDraft,
                    roots: window.searchRoots,
                    gitExecutable: gitPath,
                    environment: env
                ).prefix(10).map(\.fileURL)
            }
            await loadSuggestions()
        }
    }

    @ViewBuilder
    private var suggestedSection: some View {
        let actionsByID = Dictionary(uniqueKeysWithValues: buildCandidateActions().map { ($0.candidate.id, $0) })
        let resolved = state.suggestions.compactMap { suggestion -> (ChatContextSuggestion, ContextCandidateAction)? in
            guard let action = actionsByID[suggestion.candidateID] else { return nil }
            return (suggestion, action)
        }
        if state.isSuggesting && resolved.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text("Suggested")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.7)
            }
        } else if !resolved.isEmpty {
            HStack(spacing: 4) {
                Image(systemName: "sparkles")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text("Suggested")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            ForEach(resolved, id: \.0.id) { suggestion, action in
                Button {
                    action.perform()
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(action.candidate.title)
                            .lineLimit(1)
                        Text(suggestion.reason)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            Divider()
        }
    }

    private func buildCandidateActions() -> [ContextCandidateAction] {
        var actions: [ContextCandidateAction] = []
        let existingAttachments = window.chatComposer(for: chatID).attachments
            + (window.chats.session(chatID)?.pinnedContext.map(\.attachment) ?? [])
        let attachedKinds = Set(existingAttachments.map(\.kind))
        let attachedFilePaths = Set(existingAttachments.filter { $0.kind == .file }.compactMap(\.path))
        let attachedSelectionTitles = Set(existingAttachments.filter { $0.kind == .selection }.map(\.title))
        let attachedOutputTitles = Set(existingAttachments.filter { $0.kind == .build || $0.kind == .terminal }.map(\.title))

        if let selection = window.lastChatSelection, !attachedSelectionTitles.contains(selection.title) {
            actions.append(ContextCandidateAction(
                candidate: ChatContextCandidate(
                    id: "selection",
                    kind: .selection,
                    title: "Selection · " + selection.title,
                    detail: String(selection.text.prefix(100))
                ),
                perform: { pick(selection) }
            ))
        }

        if !window.findViewState.results.isEmpty, !attachedKinds.contains(.findResults) {
            let paths = window.findViewState.results.prefix(4).map(\.relativePath).joined(separator: ", ")
            actions.append(ContextCandidateAction(
                candidate: ChatContextCandidate(
                    id: "findResults",
                    kind: .findResults,
                    title: "Current Find Results",
                    detail: "\(window.findViewState.queryText): \(paths)"
                ),
                perform: {
                    if let attachment = window.findChatContext() { pick(attachment) }
                }
            ))
        }

        if window.problemCount > 0, !attachedKinds.contains(.problems) {
            let firstProblem = window.problemsChatContext().map { String($0.text.prefix(100)) } ?? "\(window.problemCount) problems"
            actions.append(ContextCandidateAction(
                candidate: ChatContextCandidate(
                    id: "problems",
                    kind: .problems,
                    title: "Current Problems (\(window.problemCount))",
                    detail: firstProblem
                ),
                perform: {
                    if let attachment = window.problemsChatContext() { pick(attachment) }
                }
            ))
        }

        let hasUncommittedChanges = existingAttachments.contains {
            $0.kind == .changes && $0.title.hasPrefix("Uncommitted Changes (")
        }
        if let git = window.git, !git.status.changes.isEmpty, !hasUncommittedChanges {
            let paths = git.status.changes.prefix(4).map(\.path).joined(separator: ", ")
            actions.append(ContextCandidateAction(
                candidate: ChatContextCandidate(
                    id: "gitChanges",
                    kind: .gitChanges,
                    title: "Uncommitted Git Changes (\(git.status.changes.count))",
                    detail: paths
                ),
                perform: {
                    Task {
                        if let attachment = await window.gitChangesChatContext() { pick(attachment) }
                    }
                }
            ))
        }

        func outputAction(_ entry: SmartEntry) -> ContextCandidateAction? {
            let isBuild = window.taskRuns.run(entry.id) != nil
            let title = (isBuild ? "Build · " : "Terminal · ") + entry.title
            guard !attachedOutputTitles.contains(title) else { return nil }
            return ContextCandidateAction(
                candidate: ChatContextCandidate(
                    id: "output:\(entry.id)",
                    kind: isBuild ? .build : .terminal,
                    title: title,
                    detail: buildStateDetail(entry)
                ),
                perform: {
                    if let attachment = window.outputChatContext(entry) { pick(attachment) }
                }
            )
        }

        // Failed builds before files: the 4,096-token model sees only the first 10 candidates.
        let failedBuilds = window.taskRuns.entries.filter { entry in
            if case .exited(let code)? = window.taskRuns.run(entry.id)?.state { return code != 0 }
            return false
        }
        actions += failedBuilds.prefix(2).compactMap(outputAction)

        // Files before outputs and skills, so they survive the model's candidate limit: the focused
        // file, then files ranked for the draft (measured: 18/18 drafts had the right file among 10,
        // versus 14/18 with path-word matching), else open files and path-word matches.
        let filesByURL = Dictionary(state.files.map { (FileNode.canonical($0.url), $0) }, uniquingKeysWith: { a, _ in a })
        var fileURLs: [URL] = []
        if let focused = window.activeEditorBuffer?.url { fileURLs.append(FileNode.canonical(focused)) }
        if !state.draftFileURLs.isEmpty {
            fileURLs += state.draftFileURLs.map(FileNode.canonical)
        } else {
            let draftWords = Set(
                draft.lowercased()
                    .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                    .map(String.init)
                    .filter { $0.count >= 3 }
            )
            let openURLs = Set(window.folders.entries.compactMap { $0.kind == .file ? $0.url.map(FileNode.canonical) : nil })
            let rankedFiles = state.files.sorted { lhs, rhs in
                let lOpen = openURLs.contains(FileNode.canonical(lhs.url))
                let rOpen = openURLs.contains(FileNode.canonical(rhs.url))
                let lHits = draftWords.reduce(0) { $0 + (lhs.path.lowercased().contains($1) ? 1 : 0) }
                let rHits = draftWords.reduce(0) { $0 + (rhs.path.lowercased().contains($1) ? 1 : 0) }
                if lHits != rHits { return lHits > rHits }
                if lOpen != rOpen { return lOpen && !rOpen }
                return lhs.path < rhs.path
            }
            fileURLs += rankedFiles.prefix(10).map { FileNode.canonical($0.url) }
        }
        var seenFiles = Set<URL>()
        for url in fileURLs where seenFiles.insert(url).inserted && seenFiles.count <= 10 {
            let relPath = window.chatPath(for: url)
            if attachedFilePaths.contains(relPath) || attachedFilePaths.contains(url.path) { continue }
            let displayPath: String
            if let file = filesByURL[url] {
                displayPath = window.folders.references.isEmpty ? file.path : file.root.lastPathComponent + "/" + file.path
            } else {
                displayPath = url.lastPathComponent
            }
            actions.append(ContextCandidateAction(
                candidate: ChatContextCandidate(
                    id: "file:\(url.path)",
                    kind: .file,
                    title: url.lastPathComponent,
                    detail: displayPath
                ),
                perform: {
                    if let attachment = window.fileChatContext(url) { pick(attachment) }
                }
            ))
        }

        let failedIDs = Set(failedBuilds.prefix(2).map(\.id))
        let outputs = (window.terminals.entries + window.taskRuns.entries).filter { !failedIDs.contains($0.id) }
        actions += outputs.prefix(4).compactMap(outputAction)

        for skill in matchingSkills.prefix(4) {
            actions.append(ContextCandidateAction(
                candidate: ChatContextCandidate(
                    id: "skill:\(skill.id)",
                    kind: .skill,
                    title: "Skill · " + skill.name,
                    detail: skill.description
                ),
                perform: { pickSkill(skill) }
            ))
        }

        return actions
    }

    /// Tells the model whether a build failed, so drafts about errors pick its output.
    private func buildStateDetail(_ entry: SmartEntry) -> String {
        switch window.taskRuns.run(entry.id)?.state {
        case .running: "running"
        case .exited(let code) where code != 0: "failed with exit code \(code)"
        case .exited: "succeeded"
        case .stopped: "stopped"
        case nil: entry.title
        }
    }

    private func loadSuggestions() async {
        guard window.intelligenceAvailability.isAvailable else { return }
        let candidates = buildCandidateActions().map(\.candidate)
        guard !candidates.isEmpty else { return }
        // Only run suggestions when there is a draft or active workspace signal (problems/selection/find).
        let trimmedDraft = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasActiveSignal = window.problemCount > 0
            || window.lastChatSelection != nil
            || !window.findViewState.results.isEmpty
            || (window.git?.status.changes.isEmpty == false)
        guard !trimmedDraft.isEmpty || hasActiveSignal else { return }

        let request = ChatContextSuggestionRequest(draft: trimmedDraft, candidates: candidates)
        let provider = window.intelligenceProvider
        state.isSuggesting = true
        let suggested = await Task.detached(priority: .utility) {
            await provider.suggestChatContext(request)
        }.value
        guard !Task.isCancelled else {
            state.isSuggesting = false
            return
        }
        state.isSuggesting = false
        state.suggestions = suggested
    }
}
