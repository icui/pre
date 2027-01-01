import AppKit
import EditorCore
import PreWorkspaceUI
import SwiftUI

/// The Mac's Find in Files state: the shared search plus searches the on-device model proposes.
@MainActor
final class WorkspaceFindState: FindInFilesState {
    /// Structured search plan proposed by the model; the person edits or confirms it before it runs.
    @Published var modelProposal: SearchQueryProposal?
    @Published private(set) var isProposingSearch: Bool = false

    private var prewarmTask: Task<Void, Never>?
    private var proposalTask: Task<Void, Never>?

    override func searchWillChange() {
        proposalTask?.cancel()
        proposalTask = nil
        isProposingSearch = false
    }

    override func scheduleSearch(in host: any FindInFilesHost, immediate: Bool = false, refreshing: Bool = false) {
        modelProposal = nil
        super.scheduleSearch(in: host, immediate: immediate, refreshing: refreshing)
    }

    override func searchDidStart(_ query: SearchQuery, in host: any FindInFilesHost) {
        guard let window = host as? WorkspaceWindowModel, window.intelligenceAvailability.isAvailable,
              window.settings.bool(for: .intelligenceIntentAutoTrigger),
              WorkspaceSearchEngine.looksLikeNaturalLanguageQuery(query.pattern, isRegex: query.isRegex) else { return }
        requestSearchProposal(in: window, immediate: false)
    }

    override func reset() {
        prewarmTask?.cancel(); prewarmTask = nil
        modelProposal = nil
        super.reset()
    }

    func clearModelState() {
        dismissModelProposal()
        clearActiveSearchPlan()
    }

    func dismissModelProposal() {
        searchWillChange()
        modelProposal = nil
    }

    /// Copies the model's proposed primary search into the editable controls without running it yet,
    /// so the user can tweak pattern, flags, or filters first.
    func editModelProposal() {
        guard let proposal = modelProposal else { return }
        clearActiveSearchPlan()
        adopt(proposal.proposedQuery)
        modelProposal = nil
        focusRequest += 1
    }

    /// Applies the model's proposed search plan and runs it (multi-clause fan-out when multiple
    /// clauses or path/co-occurrence tools are present).
    func applyModelProposal(in window: WorkspaceWindowModel) {
        guard let proposal = modelProposal else { return }
        let plan = proposal.searchPlan
        adopt(proposal.proposedQuery)
        modelProposal = nil

        let needsPlanEngine = plan.clauses.count > 1
            || plan.clauses.contains(where: { $0.tool == .path || $0.tool == .coOccurring })
        if needsPlanEngine {
            executeSearchPlan(plan, in: window)
        } else {
            scheduleSearch(in: window, immediate: true)
        }
    }

    func prewarmSearchProposal(in window: WorkspaceWindowModel) {
        guard window.mainFolder != nil, window.intelligenceAvailability.isAvailable else { return }
        let provider = window.intelligenceProvider
        let baseRequest = window.makeSearchProposalRequest(question: "", respectGitignore: respectGitignore)
        let roots = window.searchRoots
        let respectGI = respectGitignore
        prewarmTask?.cancel()
        prewarmTask = Task.detached(priority: .utility) {
            async let warmModel: Void = provider.prewarmSearchProposal(for: baseRequest)
            // Index declared names in parallel so the first question doesn't wait for it.
            async let warmIndex: Void = {
                let env = await AppEnvironmentStore.shared.environment()
                let gitPath = ShellEnvironment.resolveExecutable(named: "git", in: env)?.path ?? "/usr/bin/git"
                await WorkspaceNameIndex.shared.prewarm(roots: roots, respectGitignore: respectGI, gitExecutable: gitPath, environment: env)
            }()
            _ = await (warmModel, warmIndex)
        }
    }

    func requestSearchProposal(in window: WorkspaceWindowModel, immediate: Bool = false) {
        let question = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, window.mainFolder != nil, window.intelligenceAvailability.isAvailable else {
            proposalTask?.cancel()
            proposalTask = nil
            isProposingSearch = false
            return
        }
        let generation = searchGeneration
        let provider = window.intelligenceProvider
        let proposalRequest = window.makeSearchProposalRequest(question: question, respectGitignore: respectGitignore)
        let roots = window.searchRoots
        let respectGI = respectGitignore

        proposalTask?.cancel()
        isProposingSearch = true
        proposalTask = Task { @MainActor [weak self, weak window] in
            if !immediate {
                try? await Task.sleep(for: .milliseconds(220))
            }
            guard !Task.isCancelled, let self, let window,
                  self.searchGeneration == generation,
                  self.queryText.trimmingCharacters(in: .whitespacesAndNewlines) == question,
                  window.intelligenceAvailability.isAvailable else {
                self?.isProposingSearch = false
                return
            }

            // Ground the model in real names from the workspace instead of letting it guess them.
            let env = await AppEnvironmentStore.shared.environment()
            let gitPath = ShellEnvironment.resolveExecutable(named: "git", in: env)?.path ?? "/usr/bin/git"
            let vocabulary = await WorkspaceNameIndex.shared.vocabulary(
                for: question,
                roots: roots,
                respectGitignore: respectGI,
                gitExecutable: gitPath,
                environment: env
            )
            guard !Task.isCancelled, self.searchGeneration == generation else {
                self.isProposingSearch = false
                return
            }
            let groundedRequest = proposalRequest.with(vocabulary: vocabulary)
            let proposal = await Task.detached(priority: .userInitiated) {
                await provider.proposeSearch(groundedRequest)
            }.value

            guard !Task.isCancelled,
                  self.searchGeneration == generation,
                  self.queryText.trimmingCharacters(in: .whitespacesAndNewlines) == question,
                  window.intelligenceAvailability.isAvailable else {
                self.isProposingSearch = false
                return
            }
            self.isProposingSearch = false
            self.proposalTask = nil
            if let proposal {
                self.modelProposal = proposal
            }
        }
    }
}

extension WorkspaceWindowModel: FindInFilesHost {
    var isFindInFilesShown: Bool { area.shownEntries.contains(SmartEntry.findID) }
    var canFilterChangedFiles: Bool { git != nil }

    func findInFilesTools(changedFilesOnly: Bool) async -> FindInFilesTools {
        let env = await AppEnvironmentStore.shared.environment()
        return FindInFilesTools(gitExecutable: ShellEnvironment.resolveExecutable(named: "git", in: env)?.path ?? "/usr/bin/git",
                                environment: env)
    }
}

// MARK: - Header Controls (in EntryCardContent)

/// Compact status and refresh controls placed in the Find popup/pane header.
struct FindHeaderControls: View {
    @ObservedObject var window: WorkspaceWindowModel
    @ObservedObject var state: WorkspaceFindState

    var body: some View {
        HStack(spacing: 6) {
            FindStatusLabel(state: state)

            Button {
                window.newChat(attachments: window.findChatContext().map { [$0] } ?? [])
            } label: {
                Image(systemName: "bubble.left.and.bubble.right")
            }
            .buttonStyle(FlatToolbarButtonStyle())
            .disabled(state.results.isEmpty)
            .help("Ask in Chat: start a chat with these results attached")
            .accessibilityLabel("Ask in Chat")

            FindRefreshButton(state: state, host: window)
                .labelStyle(.iconOnly)
                .buttonStyle(FlatToolbarButtonStyle())
        }
    }
}

// MARK: - Main Find in Files View

/// Find in Files on the Mac: the shared view with on-device search proposals, **Add to Chat** and
/// **Reveal in Finder**.
struct FindInFilesView: View {
    @ObservedObject var window: WorkspaceWindowModel
    @ObservedObject var state: WorkspaceFindState
    var deferAutoFocus: Bool = false

    var body: some View {
        FindInFilesContent(
            state: state,
            host: window,
            projectName: window.mainFolder == nil ? nil : window.projectName ?? "workspace",
            referenceCount: window.folders.references.count,
            canAutoFocus: !deferAutoFocus,
            open: { window.openSearchMatch($0, match: $1, placement: $2) },
            escape: { window.escape() }
        ) {
            proposeButton
        } banners: {
            if let proposal = state.modelProposal {
                Divider()
                proposalBanner(proposal)
            }
            if let plan = state.activeSearchPlan {
                Divider()
                activePlanBanner(plan)
            }
        } fileHeader: { file, header in
            header.contextMenu {
                if let first = file.matches.first {
                    Button("Open First Match") { window.openSearchMatch(file, match: first) }
                    Button("Open in Pane") { window.openSearchMatch(file, match: first, placement: .pane) }
                    Button("Open in Background") { window.openInBackground([file.fileURL]) }
                    Divider()
                    OpenInSplitMenuItems(edges: [.right, .bottom]) { window.openSearchMatch(file, match: first, placement: .split($0)) }
                    Divider()
                }
                folderItems(file)
            }
        } matchRow: { file, match, row in
            row.contextMenu {
                AddToChatAction(window: window) {
                    .selection(match.previewText, path: window.chatPath(for: file.fileURL), firstLine: match.line, lastLine: match.line)
                }
                Button("Open") { open(file, match) }
                Button("Open in Pane") { open(file, match, .pane) }
                Divider()
                OpenInSplitMenuItems { open(file, match, .split($0)) }
                Divider()
                folderItems(file)
            }
        }
        .onAppear { state.prewarmSearchProposal(in: window) }
        .onChange(of: state.focusRequest) { state.prewarmSearchProposal(in: window) }
        .onExitCommand { window.escape() }
    }

    private func open(_ file: SearchFileResult, _ match: SearchMatch, _ placement: LinkPlacement = .automatic) {
        state.selectedMatchID = state.matchRowID(file: file, match: match)
        window.openSearchMatch(file, match: match, placement: placement)
    }

    @ViewBuilder private func folderItems(_ file: SearchFileResult) -> some View {
        Button(EditorCommand.openContainingFolder.descriptor.title) { window.openContainingFolder(file.fileURL) }
        Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file.fileURL]) }
    }

    @ViewBuilder private var proposeButton: some View {
        if window.intelligenceAvailability.isAvailable && !state.queryText.isEmpty {
            Button {
                state.requestSearchProposal(in: window, immediate: true)
            } label: {
                Group {
                    if state.isProposingSearch {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.65)
                    } else {
                        Image(systemName: "sparkles")
                            .font(.system(size: 12.5))
                            .foregroundStyle(state.modelProposal != nil ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                    }
                }
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(state.isProposingSearch || window.mainFolder == nil)
            .help("Propose Structured Search from Question (On-Device Model)")
            .accessibilityLabel("Propose Structured Search")
            .accessibilityIdentifier("PreFindProposeButton")
        }
    }

    private func proposalBanner(_ proposal: SearchQueryProposal) -> some View {
        let q = proposal.proposedQuery
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 12))
                    .foregroundStyle(.paneSecondary)
                    .padding(.top, 1)
                Text(proposal.explanation)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    state.dismissModelProposal()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption)
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.paneSecondary)
                .accessibilityLabel("Dismiss Proposed Search")
                .accessibilityIdentifier("PreFindDismissProposalButton")
            }

            ProposalChipFlow(spacing: 5, lineSpacing: 4) {
                let clauses = proposal.searchPlan.clauses
                ForEach(Array(clauses.enumerated()), id: \.offset) { _, clause in
                    Text(clause.badgeLabel)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(.fill.quaternary))
                        .help(clause.badgeLabel)
                }
                if q.contentScope != .all {
                    proposalChip(q.contentScope.displayName)
                }
                if q.changedFilesOnly {
                    proposalChip("Changed Files Only")
                }
                if q.isCaseSensitive {
                    proposalChip("Case")
                }
                if q.isWholeWord {
                    proposalChip("Word")
                }
                if !q.includeGlobs.isEmpty {
                    proposalChip("in: \(q.includeGlobs.joined(separator: ", "))")
                }
                if !q.excludeGlobs.isEmpty {
                    proposalChip("not: \(q.excludeGlobs.joined(separator: ", "))")
                }
            }
            .padding(.leading, 20)

            HStack(spacing: 6) {
                Spacer(minLength: 0)
                Button("Edit") {
                    state.editModelProposal()
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .fixedSize()
                .accessibilityIdentifier("PreFindEditProposalButton")
                Button(proposal.searchPlan.clauses.count > 1 ? "Run Plan" : "Use Search") {
                    state.applyModelProposal(in: window)
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .fixedSize()
                .accessibilityIdentifier("PreFindApplyProposalButton")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.background.secondary)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("PreFindProposalBanner")
    }

    private func activePlanBanner(_ plan: SearchPlan) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .font(.system(size: 11))
                .foregroundStyle(.paneSecondary)

            ProposalChipFlow(spacing: 5, lineSpacing: 4) {
                ForEach(Array(plan.clauses.enumerated()), id: \.offset) { _, clause in
                    proposalChip(clause.badgeLabel)
                }
                if plan.contentScope != .all {
                    proposalChip(plan.contentScope.displayName)
                }
                if plan.changedFilesOnly {
                    proposalChip("Changed Files Only")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                state.dismissActiveSearchPlan(in: window)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption)
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.paneSecondary)
            .help("Return to single-query search")
            .accessibilityLabel("Clear Multi-Filter Search Plan")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.background.secondary)
        .accessibilityIdentifier("PreFindActivePlanBanner")
    }

    private func proposalChip(_ text: String) -> some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(.paneSecondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(.fill.quaternary))
            .help(text)
    }
}

/// Compact wrapping flow layout for Find in Files search proposal chips so single-line pills
/// wrap onto new rows cleanly in narrow splits instead of squeezing into tall multi-line ovals.
private struct ProposalChipFlow: Layout {
    var spacing: CGFloat = 5
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .greatestFiniteMagnitude
        let rows = layoutRows(maxWidth: maxWidth, subviews: subviews)
        let height = rows.reduce(CGFloat(0)) { acc, row in
            acc + row.height
        } + CGFloat(max(0, rows.count - 1)) * lineSpacing
        let width = proposal.width ?? (rows.map(\.width).max() ?? 0)
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = layoutRows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX
            for item in row.items {
                let itemY = y + (row.height - item.size.height) * 0.5
                subviews[item.index].place(
                    at: CGPoint(x: x, y: itemY),
                    proposal: ProposedViewSize(width: item.size.width, height: item.size.height)
                )
                x += item.size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct PlacedItem {
        let index: Int
        let size: CGSize
    }

    private struct Row {
        var items: [PlacedItem] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func layoutRows(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        let boundedProposal = ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil)

        for (index, subview) in subviews.enumerated() {
            let ideal = subview.sizeThatFits(.unspecified)
            let size: CGSize
            if maxWidth.isFinite && ideal.width > maxWidth {
                let clamped = subview.sizeThatFits(boundedProposal)
                size = CGSize(width: min(clamped.width, maxWidth), height: clamped.height)
            } else {
                size = ideal
            }

            let nextWidth = current.items.isEmpty ? size.width : current.width + spacing + size.width
            if !current.items.isEmpty && nextWidth > maxWidth {
                rows.append(current)
                current = Row()
            }
            current.items.append(PlacedItem(index: index, size: size))
            current.width = current.items.count == 1 ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
        }
        if !current.items.isEmpty {
            rows.append(current)
        }
        return rows
    }
}
