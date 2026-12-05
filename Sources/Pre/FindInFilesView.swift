import AppKit
import EditorCore
import SwiftUI

/// How clicking or activating a match in Find in Files opens the target file.
enum SearchOpenPlacement: Equatable {
    /// Opens using the window's configured `find.openResultIn` setting (default: popup).
    case configuredDefault
    /// Opens in the main area (closing the Find popup if open).
    case mainArea
    /// Opens the matched file directly as a popup card.
    case popup
    /// Opens the matched file in a split on the given edge of the focused pane.
    case split(MainAreaLayout.Edge)
}

/// Per-window state for the Find in Files smart entry (`⇧⌘F`), including streaming results,
/// cancellation, filter options, keyboard selection, and Step 16 AFM3 hooks.
@MainActor
final class WorkspaceFindState: ObservableObject {
    @Published var queryText: String = ""
    @Published var isCaseSensitive: Bool = false
    @Published var isWholeWord: Bool = false
    @Published var isRegex: Bool = false
    @Published var symbolsOnly: Bool = false
    @Published var contentScope: SearchContentScope = .all
    @Published var gitScope: SearchGitScope = .all
    @Published var includeGlobsText: String = ""
    @Published var excludeGlobsText: String = ""
    @Published var respectGitignore: Bool = true
    @Published var showFilters: Bool = false

    @Published private(set) var results: [SearchFileResult] = []
    @Published private(set) var isSearching: Bool = false
    @Published private(set) var filesScanned: Int = 0
    @Published private(set) var summary: SearchSummary?
    @Published private(set) var errorMessage: String?
    @Published var collapsedFiles: Set<URL> = []
    @Published var selectedMatchID: String?
    /// Bumped by `⇧⌘F` so `FindSearchField` takes focus and selects its text.
    @Published var focusRequest: Int = 0

    // MARK: - Step 16/25 AFM3 Hooks (omitted in UI when nil/empty)
    /// Optional structured search plan proposed by AFM3; user edits/confirms before running.
    @Published var modelProposal: SearchQueryProposal?
    /// Active multi-clause search plan currently displayed in results (when running a model plan).
    @Published private(set) var activeSearchPlan: SearchPlan?
    @Published private(set) var isRefiningSearch: Bool = false
    @Published private(set) var canRefineActivePlan: Bool = false
    /// Optional one-line relevance reasons attached to result files by Step 16's on-device model.
    @Published private(set) var modelReasons: [String: String] = [:]
    @Published private(set) var isProposingSearch: Bool = false
    @Published private(set) var isReorderingResults: Bool = false
    @Published private(set) var isModelReordered: Bool = false

    private var searchTask: Task<Void, Never>?
    private var prewarmTask: Task<Void, Never>?
    private var proposalTask: Task<Void, Never>?
    private var refineTask: Task<Void, Never>?
    private var reorderTask: Task<Void, Never>?
    private var searchGeneration: Int = 0
    private var lastExecutedQuery: SearchQuery?
    private var originalPathOrderResults: [SearchFileResult] = []
    private var activeNaturalQuestion: String?
    private var hasActedOnCurrentResults: Bool = false
    private var hasRefinedActivePlan: Bool = false

    var totalMatches: Int {
        results.reduce(0) { $0 + $1.matches.count }
    }

    var hasActiveFilters: Bool {
        !includeGlobsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !excludeGlobsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !respectGitignore
            || symbolsOnly
            || contentScope != .all
            || gitScope != .all
    }

    var currentQuery: SearchQuery {
        SearchQuery(
            pattern: queryText,
            isRegex: isRegex,
            isCaseSensitive: isCaseSensitive,
            isWholeWord: isWholeWord,
            symbolsOnly: symbolsOnly,
            contentScope: contentScope,
            gitScope: gitScope,
            includeGlobs: SearchQuery.parseGlobs(includeGlobsText),
            excludeGlobs: SearchQuery.parseGlobs(excludeGlobsText),
            respectGitignore: respectGitignore
        )
    }

    /// Bounded context payload (matched lines only, never whole files) for Step 16 AFM3 reordering.
    var modelContext: SearchModelContext {
        SearchModelContext.build(query: currentQuery, results: results)
    }

    func matchRowID(file: SearchFileResult, match: SearchMatch) -> String {
        "\(file.fileURL.path)#\(match.id)"
    }

    /// Visible matches in display order, respecting collapsed file groups.
    var visibleMatches: [(file: SearchFileResult, match: SearchMatch, id: String)] {
        var list: [(SearchFileResult, SearchMatch, String)] = []
        for file in results where !collapsedFiles.contains(file.fileURL) {
            for match in file.matches {
                list.append((file, match, matchRowID(file: file, match: match)))
            }
        }
        return list
    }

    func selectNextMatch() {
        let items = visibleMatches
        guard !items.isEmpty else { selectedMatchID = nil; return }
        if let current = selectedMatchID, let idx = items.firstIndex(where: { $0.id == current }) {
            selectedMatchID = items[(idx + 1) % items.count].id
        } else {
            selectedMatchID = items[0].id
        }
    }

    func selectPreviousMatch() {
        let items = visibleMatches
        guard !items.isEmpty else { selectedMatchID = nil; return }
        if let current = selectedMatchID, let idx = items.firstIndex(where: { $0.id == current }) {
            selectedMatchID = items[(idx - 1 + items.count) % items.count].id
        } else {
            selectedMatchID = items[items.count - 1].id
        }
    }

    func selectedTarget() -> (file: SearchFileResult, match: SearchMatch)? {
        guard let selectedMatchID else { return nil }
        for file in results {
            for match in file.matches where matchRowID(file: file, match: match) == selectedMatchID {
                return (file, match)
            }
        }
        return nil
    }

    func toggleFileCollapsed(_ fileURL: URL) {
        if collapsedFiles.contains(fileURL) {
            collapsedFiles.remove(fileURL)
        } else {
            collapsedFiles.insert(fileURL)
        }
    }

    func clearFilters(in window: WorkspaceWindowModel) {
        includeGlobsText = ""
        excludeGlobsText = ""
        respectGitignore = true
        symbolsOnly = false
        contentScope = .all
        gitScope = .all
        activeSearchPlan = nil
        scheduleSearch(in: window, immediate: true)
    }

    /// Hook for Step 16/25 (AFM3): populates an editable search proposal banner.
    func presentModelProposal(_ proposal: SearchQueryProposal) {
        modelProposal = proposal
    }

    /// Copies the model's proposed primary search into the editable controls without running it yet,
    /// so the user can tweak pattern, flags, or filters first.
    func editModelProposal() {
        guard let proposal = modelProposal else { return }
        let q = proposal.proposedQuery
        activeNaturalQuestion = proposal.question
        activeSearchPlan = nil
        queryText = q.pattern
        isRegex = q.isRegex
        isCaseSensitive = q.isCaseSensitive
        isWholeWord = q.isWholeWord
        symbolsOnly = q.symbolsOnly
        contentScope = q.contentScope
        gitScope = q.gitScope
        includeGlobsText = q.includeGlobs.joined(separator: ", ")
        excludeGlobsText = q.excludeGlobs.joined(separator: ", ")
        respectGitignore = q.respectGitignore
        if !q.includeGlobs.isEmpty || !q.excludeGlobs.isEmpty || !q.respectGitignore
            || q.contentScope != .all || q.gitScope != .all {
            showFilters = true
        }
        modelProposal = nil
        focusRequest += 1
    }

    /// Applies the model's proposed search plan and runs it (multi-clause fan-out when multiple
    /// clauses or path/co-occurrence tools are present).
    func applyModelProposal(in window: WorkspaceWindowModel) {
        guard let proposal = modelProposal else { return }
        let q = proposal.proposedQuery
        let plan = proposal.searchPlan
        activeNaturalQuestion = proposal.question
        queryText = q.pattern
        isRegex = q.isRegex
        isCaseSensitive = q.isCaseSensitive
        isWholeWord = q.isWholeWord
        symbolsOnly = q.symbolsOnly
        contentScope = q.contentScope
        gitScope = q.gitScope
        includeGlobsText = q.includeGlobs.joined(separator: ", ")
        excludeGlobsText = q.excludeGlobs.joined(separator: ", ")
        respectGitignore = q.respectGitignore
        if !q.includeGlobs.isEmpty || !q.excludeGlobs.isEmpty || !q.respectGitignore
            || q.contentScope != .all || q.gitScope != .all {
            showFilters = true
        }
        modelProposal = nil

        let needsPlanEngine = plan.clauses.count > 1
            || plan.clauses.contains(where: { $0.tool == .path || $0.tool == .coOccurring })
        if needsPlanEngine {
            hasRefinedActivePlan = false
            executeSearchPlan(plan, question: proposal.question, in: window)
        } else {
            activeSearchPlan = nil
            scheduleSearch(in: window, immediate: true, preserveNaturalQuestion: true)
        }
    }

    func dismissActiveSearchPlan(in window: WorkspaceWindowModel) {
        activeSearchPlan = nil
        canRefineActivePlan = false
        refineTask?.cancel()
        refineTask = nil
        isRefiningSearch = false
        scheduleSearch(in: window, immediate: true)
    }

    func refineActiveSearch(in window: WorkspaceWindowModel) {
        guard let plan = activeSearchPlan,
              let question = activeNaturalQuestion, !question.isEmpty,
              !hasRefinedActivePlan,
              window.mainFolder != nil,
              window.intelligenceAvailability.isAvailable else { return }

        let generation = searchGeneration
        let provider = window.intelligenceProvider
        let roots = window.searchRoots
        let respectGI = plan.respectGitignore

        refineTask?.cancel()
        isRefiningSearch = true
        refineTask = Task { @MainActor [weak self, weak window] in
            guard let self, let window else { return }
            let env = await AppEnvironmentStore.shared.environment()
            let gitPath = ShellEnvironment.resolveExecutable(named: "git", in: env)?.path ?? "/usr/bin/git"
            // Paths ranked for the question (by name words, declared names and meaning), not the
            // first files in listing order.
            let samplePaths = await WorkspaceNameIndex.shared.rankedFiles(
                for: question,
                roots: roots,
                respectGitignore: respectGI,
                gitExecutable: gitPath,
                environment: env
            ).prefix(50).map(\.relativePath)
            guard !Task.isCancelled, self.searchGeneration == generation else {
                self.isRefiningSearch = false
                return
            }

            let request = SearchRefinementRequest(
                question: question,
                previousClauses: plan.clauses,
                samplePaths: samplePaths,
                respectGitignore: respectGI
            )
            let refined = await Task.detached(priority: .userInitiated) {
                await provider.refineSearch(request)
            }.value

            guard !Task.isCancelled, self.searchGeneration == generation else {
                self.isRefiningSearch = false
                return
            }
            self.isRefiningSearch = false
            self.refineTask = nil
            self.hasRefinedActivePlan = true
            self.canRefineActivePlan = false
            if let refined {
                self.executeSearchPlan(refined.searchPlan, question: question, in: window)
            }
        }
    }

    private func executeSearchPlan(_ plan: SearchPlan, question: String, in window: WorkspaceWindowModel) {
        searchGeneration += 1
        let generation = searchGeneration
        searchTask?.cancel(); searchTask = nil
        proposalTask?.cancel(); proposalTask = nil
        refineTask?.cancel(); refineTask = nil
        reorderTask?.cancel(); reorderTask = nil
        isProposingSearch = false
        isRefiningSearch = false
        isReorderingResults = false
        isModelReordered = false
        hasActedOnCurrentResults = false
        originalPathOrderResults = []
        activeNaturalQuestion = question
        activeSearchPlan = plan
        canRefineActivePlan = false
        errorMessage = nil
        modelReasons = [:]

        let roots = window.searchRoots
        guard !roots.isEmpty else {
            results = []
            summary = nil
            isSearching = false
            filesScanned = 0
            selectedMatchID = nil
            return
        }

        let openOverrides = window.dirtyBufferTexts
        let querySnapshot = currentQuery
        lastExecutedQuery = querySnapshot

        searchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            self.isSearching = true
            self.results = []
            self.summary = nil
            self.filesScanned = 0
            self.collapsedFiles = []
            self.selectedMatchID = nil

            let env = await AppEnvironmentStore.shared.environment()
            guard !Task.isCancelled, self.searchGeneration == generation else { return }
            let gitPath = ShellEnvironment.resolveExecutable(named: "git", in: env)?.path ?? "/usr/bin/git"

            let stream = WorkspaceSearchEngine.searchPlan(
                plan: plan,
                roots: roots,
                openFileOverrides: openOverrides,
                gitExecutable: gitPath,
                environment: env
            )

            for await event in stream {
                guard !Task.isCancelled, self.searchGeneration == generation else { return }
                switch event {
                case .fileMatched(let file):
                    self.results.append(file)
                    if self.selectedMatchID == nil,
                       let firstMatch = file.matches.first {
                        self.selectedMatchID = self.matchRowID(file: file, match: firstMatch)
                    }
                case .progress(let scanned):
                    self.filesScanned = scanned
                case .finished(let summary):
                    self.isSearching = false
                    self.filesScanned = summary.filesScanned
                    self.summary = summary
                    self.originalPathOrderResults = self.results
                    self.canRefineActivePlan = !self.hasRefinedActivePlan
                        && self.results.count <= 1
                        && window.intelligenceAvailability.isAvailable
                    if self.results.count >= 2 && !self.hasActedOnCurrentResults {
                        self.scheduleResultReordering(in: window, generation: generation, query: querySnapshot)
                    }
                case .failed(let error):
                    self.isSearching = false
                    self.results = []
                    self.summary = nil
                    self.errorMessage = error.message
                }
            }
        }
    }

    func dismissModelProposal() {
        proposalTask?.cancel()
        proposalTask = nil
        isProposingSearch = false
        modelProposal = nil
    }

    func noteUserActedOnResults() {
        hasActedOnCurrentResults = true
        reorderTask?.cancel()
        reorderTask = nil
        isReorderingResults = false
    }

    func restorePathOrder() {
        reorderTask?.cancel()
        reorderTask = nil
        isReorderingResults = false
        if !originalPathOrderResults.isEmpty {
            results = originalPathOrderResults
        }
        modelReasons = [:]
        isModelReordered = false
    }

    /// Back to a fresh Find: no query, default options, no results (closing its pane).
    func reset() {
        searchTask?.cancel(); searchTask = nil
        prewarmTask?.cancel(); prewarmTask = nil
        clearModelState()
        searchGeneration += 1
        queryText = ""
        isCaseSensitive = false
        isWholeWord = false
        isRegex = false
        symbolsOnly = false
        contentScope = .all
        gitScope = .all
        includeGlobsText = ""
        excludeGlobsText = ""
        respectGitignore = true
        showFilters = false
        results = []
        isSearching = false
        filesScanned = 0
        summary = nil
        errorMessage = nil
        collapsedFiles = []
        selectedMatchID = nil
        lastExecutedQuery = nil
        originalPathOrderResults = []
        activeNaturalQuestion = nil
        hasActedOnCurrentResults = false
        hasRefinedActivePlan = false
    }

    func clearModelState() {
        proposalTask?.cancel()
        proposalTask = nil
        refineTask?.cancel()
        refineTask = nil
        reorderTask?.cancel()
        reorderTask = nil
        isProposingSearch = false
        isRefiningSearch = false
        isReorderingResults = false
        modelProposal = nil
        activeSearchPlan = nil
        canRefineActivePlan = false
        if isModelReordered && !originalPathOrderResults.isEmpty {
            results = originalPathOrderResults
        }
        modelReasons = [:]
        isModelReordered = false
    }

    func prewarmSearchProposal(in window: WorkspaceWindowModel) {
        guard window.mainFolder != nil, window.intelligenceAvailability.isAvailable else { return }
        let provider = window.intelligenceProvider
        let baseRequest = window.makeSearchProposalRequest(question: "", respectGitignore: respectGitignore)
        let roots = window.searchRoots
        let respectGI = respectGitignore
        prewarmTask?.cancel()
        prewarmTask = Task.detached(priority: .utility) {
            await provider.prewarmSearchProposal(for: baseRequest)
            // Index declared names now so the first question doesn't wait for it.
            let env = await AppEnvironmentStore.shared.environment()
            let gitPath = ShellEnvironment.resolveExecutable(named: "git", in: env)?.path ?? "/usr/bin/git"
            await WorkspaceNameIndex.shared.prewarm(roots: roots, respectGitignore: respectGI, gitExecutable: gitPath, environment: env)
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
                self.presentModelProposal(proposal)
            }
        }
    }

    private func scheduleResultReordering(in window: WorkspaceWindowModel, generation: Int, query: SearchQuery) {
        guard results.count >= 2, !hasActedOnCurrentResults, window.intelligenceAvailability.isAvailable else {
            return
        }
        let provider = window.intelligenceProvider
        let boundedContext = SearchModelContext.build(
            query: query,
            results: results,
            maxFiles: 16,
            maxSamplesPerFile: 3,
            maxLineLength: 100
        )
        let reorderRequest = SearchReorderRequest(originalQuestion: activeNaturalQuestion, context: boundedContext)

        reorderTask?.cancel()
        isReorderingResults = true
        reorderTask = Task { @MainActor [weak self, weak window] in
            guard let self, let window else { return }
            let reordering = await Task.detached(priority: .utility) {
                await provider.reorderSearchResults(reorderRequest)
            }.value

            guard !Task.isCancelled,
                  self.searchGeneration == generation,
                  !self.hasActedOnCurrentResults,
                  window.intelligenceAvailability.isAvailable else {
                self.isReorderingResults = false
                return
            }
            self.isReorderingResults = false
            self.reorderTask = nil
            if let reordering {
                self.applyModelReordering(reordering)
                self.isModelReordered = true
            }
        }
    }

    /// Hook for Step 16 (AFM3): reorders existing result files with one-line reasons without inventing files.
    func applyModelReordering(_ reordering: SearchModelReordering) {
        let applied = reordering.apply(to: results)
        results = applied.map(\.result)
        var reasons: [String: String] = [:]
        for item in applied {
            if let reason = item.reason, !reason.isEmpty {
                reasons[item.result.modelKey] = reason
            }
        }
        modelReasons = reasons
    }

    func cancelSearch() {
        searchGeneration += 1
        searchTask?.cancel()
        searchTask = nil
        proposalTask?.cancel()
        proposalTask = nil
        reorderTask?.cancel()
        reorderTask = nil
        isSearching = false
        isProposingSearch = false
        isReorderingResults = false
    }

    func scheduleSearch(in window: WorkspaceWindowModel, immediate: Bool = false, preserveNaturalQuestion: Bool = false) {
        searchGeneration += 1
        let generation = searchGeneration
        searchTask?.cancel()
        searchTask = nil
        proposalTask?.cancel()
        proposalTask = nil
        refineTask?.cancel()
        refineTask = nil
        reorderTask?.cancel()
        reorderTask = nil
        isProposingSearch = false
        isRefiningSearch = false
        isReorderingResults = false
        isModelReordered = false
        hasActedOnCurrentResults = false
        originalPathOrderResults = []
        activeSearchPlan = nil
        canRefineActivePlan = false
        if !preserveNaturalQuestion { activeNaturalQuestion = nil }
        modelProposal = nil
        errorMessage = nil
        modelReasons = [:]

        let query = currentQuery
        guard !query.pattern.isEmpty else {
            results = []
            summary = nil
            isSearching = false
            filesScanned = 0
            selectedMatchID = nil
            lastExecutedQuery = nil
            return
        }

        let roots = window.searchRoots
        guard !roots.isEmpty else {
            results = []
            summary = nil
            isSearching = false
            filesScanned = 0
            selectedMatchID = nil
            return
        }

        let openOverrides = window.dirtyBufferTexts
        lastExecutedQuery = query

        if window.intelligenceAvailability.isAvailable,
           window.settings.bool(for: .intelligenceIntentAutoTrigger),
           WorkspaceSearchEngine.looksLikeNaturalLanguageQuery(query.pattern, isRegex: query.isRegex) {
            requestSearchProposal(in: window, immediate: false)
        }

        searchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if !immediate {
                try? await Task.sleep(for: .milliseconds(90))
                guard !Task.isCancelled, self.searchGeneration == generation else { return }
            }

            self.isSearching = true
            self.results = []
            self.summary = nil
            self.filesScanned = 0
            self.collapsedFiles = []
            self.selectedMatchID = nil

            let env = await AppEnvironmentStore.shared.environment()
            guard !Task.isCancelled, self.searchGeneration == generation else { return }
            let gitPath = ShellEnvironment.resolveExecutable(named: "git", in: env)?.path ?? "/usr/bin/git"

            let stream = WorkspaceSearchEngine.search(
                query: query,
                roots: roots,
                openFileOverrides: openOverrides,
                gitExecutable: gitPath,
                environment: env
            )

            var pending: [SearchFileResult] = []
            var flushedFirst = false
            var lastFlush = ContinuousClock.now
            let clock = ContinuousClock()

            @MainActor func flushPending() {
                guard !pending.isEmpty else { return }
                self.results.append(contentsOf: pending)
                pending.removeAll(keepingCapacity: true)
                if self.selectedMatchID == nil,
                   let firstFile = self.results.first,
                   let firstMatch = firstFile.matches.first {
                    self.selectedMatchID = self.matchRowID(file: firstFile, match: firstMatch)
                }
                lastFlush = clock.now
            }

            for await event in stream {
                guard !Task.isCancelled, self.searchGeneration == generation else { return }
                switch event {
                case .fileMatched(let file):
                    pending.append(file)
                    let elapsed = lastFlush.duration(to: clock.now)
                    let elapsedMs = Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) / 1e15
                    if !flushedFirst || pending.count >= 16 || elapsedMs >= 32 {
                        flushedFirst = true
                        flushPending()
                    }
                case .progress(let scanned):
                    self.filesScanned = scanned
                case .finished(let summary):
                    flushPending()
                    self.isSearching = false
                    self.filesScanned = summary.filesScanned
                    self.summary = summary
                    self.originalPathOrderResults = self.results
                    if self.results.count >= 2 && !self.hasActedOnCurrentResults {
                        self.scheduleResultReordering(in: window, generation: generation, query: query)
                    }
                    if UserDefaults.standard.bool(forKey: "PreFindDebug") {
                        let firstMs = summary.timeToFirstResultMilliseconds.map { String(format: "%.1f", $0) } ?? "none"
                        NSLog("PreFind: query=%@ files=%d matches=%d scanned=%d binSkip=%d largeSkip=%d firstMs=%@ totalMs=%.1f truncated=%@",
                              query.pattern,
                              summary.filesMatched,
                              summary.totalMatches,
                              summary.filesScanned,
                              summary.skippedBinaryFiles,
                              summary.skippedLargeFiles,
                              firstMs,
                              summary.durationMilliseconds,
                              summary.wasTruncated ? "true" : "false")
                    }
                case .failed(let error):
                    self.isSearching = false
                    self.results = []
                    self.summary = nil
                    self.errorMessage = error.message
                }
            }
        }
    }

    /// Reruns after a search option changes. Skips changes made programmatically while applying
    /// a model proposal (that query already ran), so they don't cancel an active search plan.
    func optionsChanged(in window: WorkspaceWindowModel) {
        guard currentQuery != lastExecutedQuery else { return }
        scheduleSearch(in: window, immediate: true)
    }

    func refreshIfNeeded(in window: WorkspaceWindowModel) {
        if !queryText.isEmpty && (lastExecutedQuery != currentQuery || (results.isEmpty && !isSearching && errorMessage == nil && summary == nil)) {
            scheduleSearch(in: window, immediate: true)
        }
    }
}

// MARK: - Header Controls (in EntryCardContent)

/// Compact status and refresh controls placed in the Find popup/pane header.
struct FindHeaderControls: View {
    @ObservedObject var window: WorkspaceWindowModel
    @ObservedObject var state: WorkspaceFindState

    var body: some View {
        HStack(spacing: 6) {
            if state.isSearching {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.75)
                if state.totalMatches > 0 {
                    Text("\(state.totalMatches) in \(state.results.count) files…")
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                        .monospacedDigit()
                } else if state.filesScanned > 0 {
                    Text("\(state.filesScanned) files…")
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                        .monospacedDigit()
                }
            } else if let summary = state.summary, !state.queryText.isEmpty {
                Text(statusLabel(summary))
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
                    .monospacedDigit()
                    .accessibilityIdentifier("PreFindStatusLabel")
            }

            if state.isReorderingResults {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.65)
                    .help("Ranking matched files by relevance")
            } else if state.isModelReordered {
                Button {
                    state.restorePathOrder()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10))
                        Text("Relevance")
                            .font(.caption)
                    }
                    .foregroundStyle(.paneSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(.fill.quaternary))
                }
                .buttonStyle(.plain)
                .help("Sorted by on-device relevance · Click to restore path order")
                .accessibilityLabel("Sorted by relevance. Activate to restore path order.")
                .accessibilityIdentifier("PreFindOrderToggle")
            }

            Button {
                window.newChat(attachments: window.findChatContext().map { [$0] } ?? [])
            } label: {
                Image(systemName: "bubble.left.and.bubble.right")
            }
            .buttonStyle(FlatToolbarButtonStyle())
            .disabled(state.results.isEmpty)
            .help("Ask in Chat: start a chat with these results attached")
            .accessibilityLabel("Ask in Chat")

            Button {
                state.scheduleSearch(in: window, immediate: true)
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(FlatToolbarButtonStyle())
            .disabled(state.queryText.isEmpty || window.mainFolder == nil)
            .help("Refresh Search")
            .accessibilityLabel("Refresh Search")
        }
    }

    private func statusLabel(_ summary: SearchSummary) -> String {
        if summary.totalMatches == 0 {
            return "No matches"
        }
        let matchWord = summary.totalMatches == 1 ? "match" : "matches"
        let fileWord = summary.filesMatched == 1 ? "file" : "files"
        let suffix = summary.wasTruncated ? "+" : ""
        return "\(summary.totalMatches)\(suffix) \(matchWord) in \(summary.filesMatched) \(fileWord)"
    }
}

// MARK: - Main Find in Files View

struct FindInFilesView: View {
    @ObservedObject var window: WorkspaceWindowModel
    @ObservedObject var state: WorkspaceFindState
    var deferAutoFocus: Bool = false
    @Environment(\.isOccludedByPopup) private var isOccluded

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            if state.showFilters {
                Divider()
                filterBar
            }
            if let proposal = state.modelProposal {
                Divider()
                proposalBanner(proposal)
            }
            if let plan = state.activeSearchPlan {
                Divider()
                activePlanBanner(plan)
            }
            if let errorMessage = state.errorMessage {
                Divider()
                errorBanner(errorMessage)
            }
            Divider()
            resultsArea
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            state.refreshIfNeeded(in: window)
            state.prewarmSearchProposal(in: window)
        }
        .onChange(of: state.focusRequest) {
            state.prewarmSearchProposal(in: window)
        }
        .onExitCommand { window.escape() }
        .onChange(of: state.isCaseSensitive) { state.optionsChanged(in: window) }
        .onChange(of: state.isWholeWord) { state.optionsChanged(in: window) }
        .onChange(of: state.isRegex) { state.optionsChanged(in: window) }
        .onChange(of: state.symbolsOnly) { state.optionsChanged(in: window) }
        .onChange(of: state.contentScope) { state.optionsChanged(in: window) }
        .onChange(of: state.gitScope) { state.optionsChanged(in: window) }
        .onChange(of: state.respectGitignore) { state.optionsChanged(in: window) }
    }

    // MARK: - Search Controls

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13))
                .foregroundStyle(.paneSecondary)

            FindSearchField(
                text: $state.queryText,
                placeholder: window.mainFolder == nil ? "Open a folder to search…" : "Find in files…",
                focusRequest: state.focusRequest,
                canAutoFocus: !isOccluded && !deferAutoFocus,
                accessibilityID: "PreFindQueryField",
                onTextChanged: { state.scheduleSearch(in: window) },
                onSubmit: { submitFromSearchField() },
                onEscape: { window.escape() },
                onMoveDown: { state.selectNextMatch() },
                onMoveUp: { state.selectPreviousMatch() }
            )
            .frame(maxWidth: .infinity, minHeight: 22, maxHeight: 22)

            if !state.queryText.isEmpty {
                Button {
                    state.queryText = ""
                    state.scheduleSearch(in: window, immediate: true)
                    state.focusRequest += 1
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.paneTertiary)
                }
                .buttonStyle(.plain)
                .help("Clear Search")
                .accessibilityLabel("Clear Search")
            }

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

            HStack(spacing: 2) {
                FindOptionButton(
                    label: "Aa",
                    help: "Match Case",
                    isOn: $state.isCaseSensitive,
                    accessibilityID: "PreFindCaseToggle"
                )
                FindOptionButton(
                    label: "ab",
                    help: "Match Whole Word",
                    isOn: $state.isWholeWord,
                    underlined: true,
                    accessibilityID: "PreFindWholeWordToggle"
                )
                FindOptionButton(
                    label: ".*",
                    help: "Use Regular Expression",
                    isOn: $state.isRegex,
                    accessibilityID: "PreFindRegexToggle"
                )
                FindOptionButton(
                    label: "ƒ",
                    help: "Match Symbol Declarations Only",
                    isOn: $state.symbolsOnly,
                    accessibilityID: "PreFindSymbolsToggle"
                )
            }
            .padding(2)
            .background(Capsule().fill(.fill.quaternary))

            Button {
                state.showFilters.toggle()
            } label: {
                Image(systemName: state.hasActiveFilters
                      ? "line.3.horizontal.decrease.circle.fill"
                      : "line.3.horizontal.decrease.circle")
                    .font(.system(size: 14))
                    .foregroundStyle(state.hasActiveFilters || state.showFilters ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(state.showFilters ? "Hide File Filters" : "Show File Filters (Include / Exclude / .gitignore)")
            .accessibilityLabel("Toggle File Filters")
            .accessibilityIdentifier("PreFindFilterToggle")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var filterBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Include")
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
                    .frame(width: 48, alignment: .trailing)
                FindSearchField(
                    text: $state.includeGlobsText,
                    placeholder: "e.g. *.swift, Sources/**",
                    focusRequest: 0,
                    accessibilityID: "PreFindIncludeField",
                    onTextChanged: { state.scheduleSearch(in: window) },
                    onSubmit: { state.scheduleSearch(in: window, immediate: true) },
                    onEscape: { window.escape() }
                )
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.fill.quaternary))

                Text("Exclude")
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
                    .frame(width: 48, alignment: .trailing)
                FindSearchField(
                    text: $state.excludeGlobsText,
                    placeholder: "e.g. Tests/**, *.json",
                    focusRequest: 0,
                    accessibilityID: "PreFindExcludeField",
                    onTextChanged: { state.scheduleSearch(in: window) },
                    onSubmit: { state.scheduleSearch(in: window, immediate: true) },
                    onEscape: { window.escape() }
                )
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.fill.quaternary))
            }

            HStack(spacing: 12) {
                Picker("Scope", selection: $state.contentScope) {
                    ForEach(SearchContentScope.allCases, id: \.self) { scope in
                        Text(scope.displayName).tag(scope)
                    }
                }
                .pickerStyle(.menu)
                .controlSize(.small)
                .labelsHidden()
                .frame(width: 96)
                .help("Filter by file category (All, Code, Tests, Docs)")
                .accessibilityLabel("Content Scope")
                .accessibilityIdentifier("PreFindContentScopePicker")

                Picker("Git", selection: $state.gitScope) {
                    ForEach(SearchGitScope.allCases, id: \.self) { scope in
                        Text(scope.displayName).tag(scope)
                    }
                }
                .pickerStyle(.menu)
                .controlSize(.small)
                .labelsHidden()
                .frame(width: 132)
                .help("Filter by Git status or recent commits")
                .accessibilityLabel("Git Scope")
                .accessibilityIdentifier("PreFindGitScopePicker")

                Toggle("Respect .gitignore", isOn: $state.respectGitignore)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.caption)
                    .accessibilityIdentifier("PreFindGitignoreToggle")

                Spacer()

                if state.hasActiveFilters {
                    Button("Clear Filters") {
                        state.clearFilters(in: window)
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.background.secondary)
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
                if q.gitScope != .all {
                    proposalChip(q.gitScope.displayName)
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
                if plan.gitScope != .all {
                    proposalChip(plan.gitScope.displayName)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if state.isRefiningSearch {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.65)
                    .help("Refining search from workspace paths")
            } else if state.canRefineActivePlan {
                Button("Dig Deeper") {
                    state.refineActiveSearch(in: window)
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .fixedSize()
                .help("Propose broader search clauses using real workspace file paths")
                .accessibilityIdentifier("PreFindDigDeeperButton")
            }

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

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .foregroundStyle(.paneSecondary)
                .lineLimit(2)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.background.secondary)
        .accessibilityIdentifier("PreFindErrorBanner")
    }

    // MARK: - Results Area

    @ViewBuilder
    private var resultsArea: some View {
        if window.mainFolder == nil {
            ContentUnavailableView(
                "No Folder Open",
                systemImage: "magnifyingglass.circle",
                description: Text("Open a folder to search its files.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if state.queryText.isEmpty {
            let refCount = window.folders.references.count
            let scope = refCount == 0
                ? (window.mainFolder?.lastPathComponent ?? "workspace")
                : "\(window.mainFolder?.lastPathComponent ?? "workspace") and \(refCount) reference \(refCount == 1 ? "folder" : "folders")"
            let openHint: String = switch window.effectiveFindResultOpenMode {
            case .popup:
                "Press Return to open a match as a popup, or Option-click to open in the main area."
            case .mainArea, .automatic:
                "Press Return to open a match in the main area, or Option-click to open as a popup."
            case .split:
                "Press Return to open a match in a split, or Option-click to open as a popup."
            }
            ContentUnavailableView(
                "Find in Files",
                systemImage: "magnifyingglass.circle",
                description: Text("Search across \(scope). \(openHint)")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if state.errorMessage != nil {
            Spacer()
        } else if state.results.isEmpty && !state.isSearching {
            ContentUnavailableView {
                Label("No Results", systemImage: "magnifyingglass")
            } description: {
                Text(noResultsDescription)
            } actions: {
                if state.hasActiveFilters {
                    Button("Clear Filters") {
                        state.clearFilters(in: window)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let showRootLabel = window.folders.references.count > 0
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(state.results) { file in
                            FindFileGroupHeader(
                                file: file,
                                isCollapsed: state.collapsedFiles.contains(file.fileURL),
                                showRootLabel: showRootLabel,
                                modelReason: state.modelReasons[file.modelKey],
                                onToggle: { state.toggleFileCollapsed(file.fileURL) },
                                onOpenFile: { placement in
                                    state.noteUserActedOnResults()
                                    if let first = file.matches.first {
                                        window.openSearchMatch(file, match: first, placement: placement)
                                    }
                                },
                                onOpenFolder: {
                                    window.openContainingFolder(file.fileURL)
                                },
                                onRevealInFinder: {
                                    NSWorkspace.shared.activateFileViewerSelecting([file.fileURL])
                                }
                            )

                            if !state.collapsedFiles.contains(file.fileURL) {
                                ForEach(file.matches) { match in
                                    let rowID = state.matchRowID(file: file, match: match)
                                    FindMatchRow(
                                        window: window,
                                        file: file,
                                        match: match,
                                        isSelected: state.selectedMatchID == rowID,
                                        defaultOpenMode: window.effectiveFindResultOpenMode,
                                        onSelect: { state.selectedMatchID = rowID },
                                        onOpen: { placement in
                                            state.noteUserActedOnResults()
                                            state.selectedMatchID = rowID
                                            window.openSearchMatch(file, match: match, placement: placement)
                                        },
                                        onOpenFolder: {
                                            window.openContainingFolder(file.fileURL)
                                        },
                                        onRevealInFinder: {
                                            NSWorkspace.shared.activateFileViewerSelecting([file.fileURL])
                                        }
                                    )
                                    .id(rowID)
                                }
                                if file.wasTruncated {
                                    Text("Showing first \(file.matches.count) matches in this file.")
                                        .font(.caption2)
                                        .foregroundStyle(.paneTertiary)
                                        .padding(.leading, 56)
                                        .padding(.vertical, 3)
                                }
                            }
                        }
                        if state.summary?.wasTruncated == true {
                            Text("Result limit reached. Refine your query or add include/exclude filters to narrow matches.")
                                .font(.caption)
                                .foregroundStyle(.paneSecondary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .onChange(of: state.selectedMatchID) {
                    if let target = state.selectedMatchID {
                        proxy.scrollTo(target, anchor: .center)
                    }
                }
            }
            .accessibilityIdentifier("PreFindResultsList")
        }
    }

    private var noResultsDescription: String {
        var notes: [String] = []
        if state.respectGitignore { notes.append("respecting .gitignore") }
        if !state.includeGlobsText.trimmingCharacters(in: .whitespaces).isEmpty {
            notes.append("include: \(state.includeGlobsText)")
        }
        if !state.excludeGlobsText.trimmingCharacters(in: .whitespaces).isEmpty {
            notes.append("exclude: \(state.excludeGlobsText)")
        }
        if notes.isEmpty {
            return "No matches for “\(state.queryText)”."
        }
        return "No matches for “\(state.queryText)” (\(notes.joined(separator: ", ")))."
    }

    private func submitFromSearchField() {
        if let target = state.selectedTarget(), !state.isSearching {
            state.noteUserActedOnResults()
            let placement = placementFromCurrentModifiers(defaultMode: window.effectiveFindResultOpenMode)
            window.openSearchMatch(target.file, match: target.match, placement: placement)
        } else {
            state.scheduleSearch(in: window, immediate: true)
        }
    }
}

@MainActor
private func placementFromCurrentModifiers(defaultMode: FindResultOpenMode) -> SearchOpenPlacement {
    let flags = NSApp.currentEvent?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []
    if flags.contains(.option) {
        return defaultMode == .popup ? .mainArea : .popup
    }
    if flags.contains(.command) {
        return defaultMode == .split ? .mainArea : .split(.right)
    }
    return .configuredDefault
}

// MARK: - File Group Header & Match Rows

@MainActor
final class ResultRowHoverState: ObservableObject {
    @Published var isHovering = false
}

struct FindOptionButton: View {
    let label: String
    let help: String
    @Binding var isOn: Bool
    var underlined: Bool = false
    var accessibilityID: String? = nil
    @StateObject private var hover = ResultRowHoverState()

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            Text(label)
                .font(.system(size: 11, weight: isOn ? .semibold : .medium, design: .monospaced))
                .underline(underlined)
                .foregroundStyle(isOn ? Color.accentColor : .secondary)
                .frame(minWidth: 24, minHeight: 20)
                .padding(.horizontal, 4)
                .background {
                    Capsule().fill(
                        isOn ? AnyShapeStyle(Color.accentColor.opacity(0.16))
                            : hover.isHovering ? AnyShapeStyle(.fill.tertiary)
                            : AnyShapeStyle(.clear)
                    )
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovering = $0 }
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier(accessibilityID ?? "")
    }
}

private struct FindFileGroupHeader: View {
    let file: SearchFileResult
    let isCollapsed: Bool
    let showRootLabel: Bool
    let modelReason: String?
    let onToggle: () -> Void
    let onOpenFile: (SearchOpenPlacement) -> Void
    let onOpenFolder: () -> Void
    let onRevealInFinder: () -> Void
    @StateObject private var hover = ResultRowHoverState()

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.paneSecondary)
                    .frame(width: 12)

                FileTypeIconView(fileName: file.fileName, size: 13, fallbackFileSymbol: "doc.text")
                    .foregroundStyle(.paneSecondary)

                Text(file.fileName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if let dir = file.relativeDirectory {
                    Text(dir)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.paneSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                if showRootLabel {
                    Text(file.rootLabel)
                        .font(.caption2)
                        .foregroundStyle(.paneSecondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(.fill.quaternary))
                }

                Spacer(minLength: 8)

                Text("\(file.matches.count)")
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.paneSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(.fill.quaternary))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hover.isHovering ? AnyShapeStyle(.fill.quaternary) : AnyShapeStyle(.clear))
                    .padding(.horizontal, 6)
            }
            .contentShape(Rectangle())
            .onTapGesture { onToggle() }
            .onHover { hover.isHovering = $0 }
            .contextMenu {
                Button("Open First Match") { onOpenFile(.configuredDefault) }
                Button("Open as Popup") { onOpenFile(.popup) }
                Button("Open in Main Area") { onOpenFile(.mainArea) }
                Divider()
                Button("Open to the Right") { onOpenFile(.split(.right)) }
                Button("Open Below") { onOpenFile(.split(.bottom)) }
                Divider()
                Button(EditorCommand.openContainingFolder.descriptor.title) { onOpenFolder() }
                Button("Reveal in Finder") { onRevealInFinder() }
            }

            if let modelReason, !modelReason.isEmpty {
                Text(modelReason)
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
                    .lineLimit(1)
                    .padding(.leading, 36)
                    .padding(.trailing, 12)
                    .padding(.bottom, 2)
            }
        }
    }
}

private struct FindMatchRow: View {
    let window: WorkspaceWindowModel
    let file: SearchFileResult
    let match: SearchMatch
    let isSelected: Bool
    let defaultOpenMode: FindResultOpenMode
    let onSelect: () -> Void
    let onOpen: (SearchOpenPlacement) -> Void
    let onOpenFolder: () -> Void
    let onRevealInFinder: () -> Void
    @StateObject private var hover = ResultRowHoverState()

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Text("\(match.line)")
                    .font(.system(size: 11, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.paneTertiary)
                    .frame(width: 36, alignment: .trailing)

                Text(highlightedPreview)
                    .font(.system(size: 12, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture {
                onOpen(placementFromCurrentModifiers(defaultMode: defaultOpenMode))
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(file.fileName), line \(match.line): \(match.previewText)")
            .accessibilityAddTraits(.isButton)

            if hover.isHovering || isSelected {
                HStack(spacing: 4) {
                    if defaultOpenMode != .popup {
                        quickOpenButton(
                            symbol: "rectangle.center.inset.filled",
                            help: "Open Match as Popup (⌥-Click)",
                            label: "Open Match as Popup",
                            placement: .popup
                        )
                    }
                    if defaultOpenMode != .mainArea {
                        quickOpenButton(
                            symbol: "rectangle",
                            help: defaultOpenMode == .popup
                                ? "Open Match in Main Area (⌥-Click)"
                                : "Open Match in Main Area (⌘-Click)",
                            label: "Open Match in Main Area",
                            placement: .mainArea
                        )
                    }
                    if defaultOpenMode != .split {
                        quickOpenButton(
                            symbol: "rectangle.split.2x1",
                            help: "Open Match to the Right (⌘-Click)",
                            label: "Open Match to the Right",
                            placement: .split(.right)
                        )
                    }
                }
            }
        }
        .frame(height: 20)
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .padding(.vertical, 3)
        .background {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(
                    isSelected ? AnyShapeStyle(Color.accentColor.opacity(0.14))
                        : hover.isHovering ? AnyShapeStyle(.fill.quaternary)
                        : AnyShapeStyle(.clear)
                )
                .padding(.horizontal, 6)
        }
        .contentShape(Rectangle())
        .onHover { hover.isHovering = $0 }
        .contextMenu {
            AddToChatAction(window: window) {
                .selection(match.previewText, path: window.chatPath(for: file.fileURL), firstLine: match.line, lastLine: match.line)
            }
            Button("Open") { onOpen(.configuredDefault) }
            Button("Open as Popup") { onOpen(.popup) }
            Button("Open in Main Area") { onOpen(.mainArea) }
            Divider()
            Button("Open to the Right") { onOpen(.split(.right)) }
            Button("Open to the Left") { onOpen(.split(.left)) }
            Button("Open Above") { onOpen(.split(.top)) }
            Button("Open Below") { onOpen(.split(.bottom)) }
            Divider()
            Button(EditorCommand.openContainingFolder.descriptor.title) { onOpenFolder() }
            Button("Reveal in Finder") { onRevealInFinder() }
        }
    }

    private func quickOpenButton(
        symbol: String,
        help: String,
        label: String,
        placement: SearchOpenPlacement
    ) -> some View {
        Button {
            onOpen(placement)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .foregroundStyle(.paneSecondary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(label)
    }

    private var highlightedPreview: AttributedString {
        var attributed = AttributedString(match.previewText)
        let nsText = match.previewText as NSString
        let range = NSRange(location: match.previewMatchStart, length: match.previewMatchLength)
        if range.location >= 0, NSMaxRange(range) <= nsText.length, range.length > 0,
           let swiftRange = Range(range, in: match.previewText),
           let lower = AttributedString.Index(swiftRange.lowerBound, within: attributed),
           let upper = AttributedString.Index(swiftRange.upperBound, within: attributed) {
            attributed[lower..<upper].backgroundColor = Color(nsColor: .findHighlightColor).opacity(0.45)
            attributed[lower..<upper].font = .system(size: 12, weight: .semibold, design: .monospaced)
        }
        return attributed
    }
}

// MARK: - AppKit NSTextField Wrapper (instant focus, select-all, Esc & arrow handling)

final class OccludableTextField: NSTextField, PopupOccludableView {
    var isOccludedByPopup: Bool = false {
        didSet {
            guard oldValue != isOccludedByPopup else { return }
            window?.invalidateCursorRects(for: self)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if isOccludedByPopup { return nil }
        return super.hitTest(point)
    }

    override func resetCursorRects() {
        if isOccludedByPopup { return }
        super.resetCursorRects()
    }

    var onFocusChange: ((Bool) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocusChange?(true) }
        return ok
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        onFocusChange?(false)
    }

    override func cursorUpdate(with event: NSEvent) {
        if isOccludedByPopup { return }
        super.cursorUpdate(with: event)
    }
}

struct FindSearchField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let focusRequest: Int
    var canAutoFocus: Bool = true
    let accessibilityID: String
    let onTextChanged: () -> Void
    let onSubmit: () -> Void
    var onShiftSubmit: (() -> Void)? = nil
    let onEscape: () -> Void
    var onMoveDown: (() -> Void)? = nil
    var onMoveUp: (() -> Void)? = nil
    var onTab: (() -> Void)? = nil
    var onBacktab: (() -> Void)? = nil
    var onRegisterField: ((NSTextField) -> Void)? = nil
    @Environment(\.isOccludedByPopup) private var isOccluded

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = OccludableTextField()
        field.isOccludedByPopup = isOccluded
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.placeholderString = placeholder
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = context.coordinator
        field.setAccessibilityIdentifier(accessibilityID)
        field.stringValue = text
        context.coordinator.field = field
        onRegisterField?(field)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        if let occludable = field as? OccludableTextField {
            occludable.isOccludedByPopup = isOccluded
        }
        context.coordinator.parent = self
        onRegisterField?(field)
        if field.placeholderString != placeholder {
            field.placeholderString = placeholder
        }
        if field.stringValue != text {
            field.stringValue = text
        }
        if canAutoFocus && focusRequest > 0 && context.coordinator.lastFocusRequest != focusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            DispatchQueue.main.async {
                guard let window = field.window else { return }
                window.makeFirstResponder(field)
                if let editor = field.currentEditor() {
                    editor.selectAll(nil)
                }
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: FindSearchField
        weak var field: NSTextField?
        var lastFocusRequest: Int = 0

        init(parent: FindSearchField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            let next = field.stringValue
            if parent.text != next {
                parent.text = next
                parent.onTextChanged()
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onEscape()
                return true
            case #selector(NSResponder.insertNewline(_:)),
                 #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
                if shift, let onShiftSubmit = parent.onShiftSubmit {
                    onShiftSubmit()
                } else {
                    parent.onSubmit()
                }
                return true
            case #selector(NSResponder.insertTab(_:)):
                if let onTab = parent.onTab {
                    onTab()
                    return true
                }
                return false
            case #selector(NSResponder.insertBacktab(_:)):
                if let onBacktab = parent.onBacktab {
                    onBacktab()
                    return true
                }
                return false
            case #selector(NSResponder.moveDown(_:)):
                if let onMoveDown = parent.onMoveDown {
                    onMoveDown()
                    return true
                }
                return false
            case #selector(NSResponder.moveUp(_:)):
                if let onMoveUp = parent.onMoveUp {
                    onMoveUp()
                    return true
                }
                return false
            default:
                return false
            }
        }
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
