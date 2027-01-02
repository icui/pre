import EditorCore
import PreWorkspaceUI
import SwiftUI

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

/// What a chat's **+** button offers: on-device suggestions, skills, current results and output,
/// attachments to use again, and any file by name or path.
public struct ChatContextPicker<Source: ChatContextSource>: View {
    let window: Source
    let chatID: SmartEntry.ID
    let draft: String
    /// Attached to the unsent message, besides what's pinned.
    let unsent: [ChatAttachment]
    let pick: (ChatAttachment) -> Void
    let pickSkill: (AgentSkill) -> Void
    @StateObject private var state = PickerState()

    public init(window: Source, chatID: SmartEntry.ID, draft: String, unsent: [ChatAttachment],
                pick: @escaping (ChatAttachment) -> Void, pickSkill: @escaping (AgentSkill) -> Void) {
        self.window = window
        self.chatID = chatID
        self.draft = draft
        self.unsent = unsent
        self.pick = pick
        self.pickSkill = pickSkill
    }

    private var roots: [URL] { [window.chatWorkspace].compactMap { $0 } + window.referenceFolders }

    private var matchingSkills: [AgentSkill] {
        guard let session = window.chats.session(chatID) else { return [] }
        return AgentSkill.matching(state.query, in: session.attachableSkills(window.chatSkills(session)))
    }

    private var exactFile: QuickOpenFile? {
        QuickOpenFile.exact(state.query, roots: roots)
    }

    public var body: some View {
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
                        if !window.chatFind.results.isEmpty {
                            Button("Current Find Results") {
                                if let attachment = window.findChatContext() { pick(attachment) }
                            }
                        }
                        if window.contextProblemCount > 0 {
                            Button("Current Problems") {
                                if let attachment = window.problemsChatContext() { pick(attachment) }
                            }
                        }
                        if window.uncommittedChangeCount > 0 {
                            Button("Uncommitted Git Changes (\(window.uncommittedChangeCount))") {
                                Task {
                                    if let attachment = await window.gitChangesChatContext() { pick(attachment) }
                                }
                            }
                        }
                        let comments = window.chatReviewComments
                        if !comments.isEmpty {
                            ClickableDisclosureGroup("PR Review Comments (\(comments.count))", isExpanded: $state.reviewCommentsExpanded) {
                                ForEach(comments) { comment in
                                    Button(comment.title) { pick(comment.attachment()) }.help(comment.help)
                                }
                            }
                        }
                        ForEach(window.terminals.entries + window.taskRuns.entries) { entry in
                            Button((window.taskRuns.run(entry.id) == nil ? "Terminal · " : "Build · ") + entry.title) {
                                attach(entry)
                            }
                        }
                        if !window.terminalHistory.isEmpty {
                            ClickableDisclosureGroup("Terminal History (\(window.terminalHistory.count))", isExpanded: $state.historyExpanded) {
                                ForEach(window.terminalHistory) { record in
                                    Button(record.title + " · " + record.closed.formatted(date: .abbreviated, time: .shortened)) {
                                        attach(record.entry)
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
                        Button(window.referenceFolders.isEmpty || file.path.hasPrefix("/") ? file.path : file.root.lastPathComponent + "/" + file.path) {
                            attach(file.url)
                        }
                    }
                }
                .buttonStyle(ContextRowStyle())
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        #if os(macOS)
        .frame(width: 320, height: 300)
        #else
        .frame(width: 380, height: 460)
        #endif
        .task {
            let roots = roots
            let scan = Task.detached(priority: .utility) {
                QuickOpenFile.collect(roots).sorted { $0.path < $1.path }
            }
            state.files = await withTaskCancellationHandler { await scan.value } onCancel: { scan.cancel() }
            state.loading = false
            let trimmedDraft = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedDraft.isEmpty, window.intelligenceAvailability.isAvailable {
                state.draftFileURLs = await window.rankedContextFiles(for: trimmedDraft)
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
        let existingAttachments = unsent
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

        if !window.chatFind.results.isEmpty, !attachedKinds.contains(.findResults) {
            let paths = window.chatFind.results.prefix(4).map(\.relativePath).joined(separator: ", ")
            actions.append(ContextCandidateAction(
                candidate: ChatContextCandidate(
                    id: "findResults",
                    kind: .findResults,
                    title: "Current Find Results",
                    detail: "\(window.chatFind.queryText): \(paths)"
                ),
                perform: {
                    if let attachment = window.findChatContext() { pick(attachment) }
                }
            ))
        }

        if window.contextProblemCount > 0, !attachedKinds.contains(.problems) {
            let firstProblem = window.problemsChatContext().map { String($0.text.prefix(100)) } ?? "\(window.contextProblemCount) problems"
            actions.append(ContextCandidateAction(
                candidate: ChatContextCandidate(
                    id: "problems",
                    kind: .problems,
                    title: "Current Problems (\(window.contextProblemCount))",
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
        if let git = window.git, window.uncommittedChangeCount > 0, !hasUncommittedChanges {
            let paths = git.status.changes.prefix(4).map(\.path).joined(separator: ", ")
            actions.append(ContextCandidateAction(
                candidate: ChatContextCandidate(
                    id: "gitChanges",
                    kind: .gitChanges,
                    title: "Uncommitted Git Changes (\(window.uncommittedChangeCount))",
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
                    detail: window.taskRuns.run(entry.id)?.contextStatus ?? entry.title
                ),
                perform: {
                    attach(entry)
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
        if let focused = window.focusedEditorURL { fileURLs.append(FileNode.canonical(focused)) }
        if !state.draftFileURLs.isEmpty {
            fileURLs += state.draftFileURLs.map(FileNode.canonical)
        } else {
            let draftWords = Set(
                draft.lowercased()
                    .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                    .map(String.init)
                    .filter { $0.count >= 3 }
            )
            let openURLs = Set(window.area.shownEntries.compactMap { window.entry(id: $0) }.filter { $0.kind == .file }.compactMap { $0.url.map(FileNode.canonical) })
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
                displayPath = window.referenceFolders.isEmpty ? file.path : file.root.lastPathComponent + "/" + file.path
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
                    attach(url)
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

    private func attach(_ url: URL) {
        Task { if let attachment = await window.loadFileContext(url) { pick(attachment) } }
    }

    private func attach(_ entry: SmartEntry) {
        Task { if let attachment = await window.sidebarChatContext(entry) { pick(attachment) } }
    }

    private func loadSuggestions() async {
        guard window.intelligenceAvailability.isAvailable else { return }
        let candidates = buildCandidateActions().map(\.candidate)
        guard !candidates.isEmpty else { return }
        // Only run suggestions when there is a draft or active workspace signal (problems/selection/find).
        let trimmedDraft = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasActiveSignal = window.contextProblemCount > 0
            || window.lastChatSelection != nil
            || !window.chatFind.results.isEmpty
            || window.uncommittedChangeCount > 0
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

private struct ContextRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            #if os(macOS)
            .foregroundStyle(.tint)
            #else
            .foregroundStyle(.primary)
            #endif
            .opacity(configuration.isPressed ? 0.6 : 1)
            #if os(iOS)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .contentShape(Rectangle())
            .hoverEffect(.highlight)
            #endif
    }
}
