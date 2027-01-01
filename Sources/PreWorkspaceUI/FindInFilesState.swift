import EditorCore
import SwiftUI

/// The open project, as Find in Files sees it.
@MainActor
public protocol FindInFilesHost: AnyObject {
    /// Folders to search: the main folder first, then reference folders.
    var searchRoots: [SearchRoot] { get }
    /// Unsaved text by file, searched in place of what is on disk.
    var dirtyBufferTexts: [URL: String] { get }
    /// Whether Find is in a pane or popup now.
    var isFindInFilesShown: Bool { get }
    /// Whether **Changed Files Only** can be offered: the project has Git.
    var canFilterChangedFiles: Bool { get }
    /// The `git` to list files with, or nil where the device can't run one. With `changedFilesOnly`,
    /// such a device also gives the changed paths it knows.
    func findInFilesTools(changedFilesOnly: Bool) async -> FindInFilesTools
}

public struct FindInFilesTools: Sendable {
    public let gitExecutable: String?
    public let environment: [String: String]?
    /// Paths with uncommitted changes, relative to the main folder, where there is no `git` to ask.
    public let changedPaths: Set<String>?

    public init(gitExecutable: String? = nil, environment: [String: String]? = nil, changedPaths: Set<String>? = nil) {
        self.changedPaths = changedPaths
        self.gitExecutable = gitExecutable
        self.environment = environment
    }
}

/// Find in Files (`⇧⌘F`) for one project on Mac and iPad: the query and its options, streaming
/// results, cancellation, refreshing in place and the selected match. The Mac adds on-device
/// search proposals in a subclass.
@MainActor
open class FindInFilesState: ObservableObject {
    @Published public var queryText: String = ""
    @Published public var isCaseSensitive: Bool = false
    @Published public var isWholeWord: Bool = false
    @Published public var isRegex: Bool = false
    @Published public var symbolsOnly: Bool = false
    @Published public var contentScope: SearchContentScope = .all
    /// Only files with uncommitted Git changes, including new ones.
    @Published public var changedFilesOnly: Bool = false
    @Published public var includeGlobsText: String = ""
    @Published public var excludeGlobsText: String = ""
    @Published public var respectGitignore: Bool = true
    @Published public var showFilters: Bool = false

    @Published public private(set) var results: [SearchFileResult] = []
    @Published public private(set) var isSearching: Bool = false
    @Published public private(set) var filesScanned: Int = 0
    @Published public private(set) var summary: SearchSummary?
    @Published public private(set) var errorMessage: String?
    /// A corrected query offered when a plain search finds nothing (`TaskDefinitoin` → `TaskDefinition`).
    @Published public private(set) var spellingSuggestion: String?
    @Published public var collapsedFiles: Set<URL> = []
    @Published public var selectedMatchID: String?
    /// Bumped by `⇧⌘F` so `FindSearchField` takes focus and selects its text.
    @Published public var focusRequest: Int = 0

    /// The multi-clause search plan the results come from, when one is running.
    @Published public private(set) var activeSearchPlan: SearchPlan?

    private var refreshTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var suggestionTask: Task<Void, Never>?
    /// Changes with every search, so work started for an earlier one can tell it is stale.
    public private(set) var searchGeneration: Int = 0
    private var lastExecutedQuery: SearchQuery?
    private var lastRoots: [SearchRoot] = []
    /// The unsaved text the results include.
    private var lastOverrides: [URL: String] = [:]

    public init() {}

    /// A new search is replacing the current one, or Find is being cleared.
    open func searchWillChange() {}
    /// A search the person typed or chose has been queued.
    open func searchDidStart(_ query: SearchQuery, in host: any FindInFilesHost) {}

    public var totalMatches: Int {
        results.reduce(0) { $0 + $1.matches.count }
    }

    public var hasActiveFilters: Bool {
        !includeGlobsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !excludeGlobsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !respectGitignore
            || symbolsOnly
            || contentScope != .all
            || changedFilesOnly
    }

    public var currentQuery: SearchQuery {
        SearchQuery(
            pattern: queryText,
            isRegex: isRegex,
            isCaseSensitive: isCaseSensitive,
            isWholeWord: isWholeWord,
            symbolsOnly: symbolsOnly,
            contentScope: contentScope,
            changedFilesOnly: changedFilesOnly,
            includeGlobs: SearchQuery.parseGlobs(includeGlobsText),
            excludeGlobs: SearchQuery.parseGlobs(excludeGlobsText),
            respectGitignore: respectGitignore
        )
    }

    public func matchRowID(file: SearchFileResult, match: SearchMatch) -> String {
        SearchTarget(file: file, match: match).id
    }

    public func selectNextMatch() {
        selectedMatchID = SearchTarget.adjacent(in: results, collapsed: collapsedFiles,
                                               current: selectedMatchID, backwards: false)?.id
    }

    public func selectPreviousMatch() {
        selectedMatchID = SearchTarget.adjacent(in: results, collapsed: collapsedFiles,
                                               current: selectedMatchID, backwards: true)?.id
    }

    /// The selected match, unless its file is collapsed.
    public func selectedTarget() -> (file: SearchFileResult, match: SearchMatch)? {
        guard let selectedMatchID else { return nil }
        for file in results where !collapsedFiles.contains(file.fileURL) {
            for match in file.matches where matchRowID(file: file, match: match) == selectedMatchID {
                return (file, match)
            }
        }
        return nil
    }

    public func toggleFileCollapsed(_ fileURL: URL) {
        if collapsedFiles.contains(fileURL) {
            collapsedFiles.remove(fileURL)
        } else {
            collapsedFiles.insert(fileURL)
        }
    }

    public func clearFilters(in host: any FindInFilesHost) {
        includeGlobsText = ""
        excludeGlobsText = ""
        respectGitignore = true
        symbolsOnly = false
        contentScope = .all
        changedFilesOnly = false
        activeSearchPlan = nil
        scheduleSearch(in: host, immediate: true)
    }

    /// Puts a whole query in the controls without running it, showing the filters it uses.
    public func adopt(_ query: SearchQuery) {
        queryText = query.pattern
        isRegex = query.isRegex
        isCaseSensitive = query.isCaseSensitive
        isWholeWord = query.isWholeWord
        symbolsOnly = query.symbolsOnly
        contentScope = query.contentScope
        changedFilesOnly = query.changedFilesOnly
        includeGlobsText = query.includeGlobs.joined(separator: ", ")
        excludeGlobsText = query.excludeGlobs.joined(separator: ", ")
        respectGitignore = query.respectGitignore
        if !query.includeGlobs.isEmpty || !query.excludeGlobs.isEmpty || !query.respectGitignore
            || query.contentScope != .all || query.changedFilesOnly {
            showFilters = true
        }
    }

    public func clearActiveSearchPlan() {
        activeSearchPlan = nil
    }

    public func dismissActiveSearchPlan(in host: any FindInFilesHost) {
        activeSearchPlan = nil
        scheduleSearch(in: host, immediate: true)
    }

    public func executeSearchPlan(_ plan: SearchPlan, in host: any FindInFilesHost, refreshing: Bool = false) {
        searchGeneration += 1
        let generation = searchGeneration
        searchTask?.cancel(); searchTask = nil
        searchWillChange()
        clearSpellingSuggestion()
        activeSearchPlan = plan
        errorMessage = nil

        let roots = host.searchRoots
        guard !roots.isEmpty else {
            results = []
            summary = nil
            isSearching = false
            filesScanned = 0
            selectedMatchID = nil
            return
        }

        let openOverrides = host.dirtyBufferTexts
        let querySnapshot = currentQuery
        lastExecutedQuery = querySnapshot
        lastOverrides = openOverrides
        lastRoots = roots

        searchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            self.isSearching = true
            self.filesScanned = 0
            if !refreshing {
                self.results = []
                self.summary = nil
                self.collapsedFiles = []
                self.selectedMatchID = nil
            }

            let tools = await host.findInFilesTools(changedFilesOnly: plan.changedFilesOnly)
            guard !Task.isCancelled, self.searchGeneration == generation else { return }

            let stream = WorkspaceSearchEngine.searchPlan(
                plan: plan,
                roots: roots,
                openFileOverrides: openOverrides,
                gitExecutable: tools.gitExecutable,
                environment: tools.environment
            )

            var pending: [SearchFileResult] = []
            for await event in stream {
                guard !Task.isCancelled, self.searchGeneration == generation else { return }
                switch event {
                case .fileMatched(let file):
                    if refreshing { pending.append(file); continue }
                    self.results.append(file)
                    if self.selectedMatchID == nil,
                       let firstMatch = file.matches.first {
                        self.selectedMatchID = self.matchRowID(file: file, match: firstMatch)
                    }
                case .progress(let scanned):
                    self.filesScanned = scanned
                case .finished(let summary):
                    if refreshing { self.swapResults(pending) }
                    self.isSearching = false
                    self.filesScanned = summary.filesScanned
                    self.summary = summary
                case .failed(let error):
                    self.isSearching = false
                    self.results = []
                    self.summary = nil
                    self.errorMessage = error.message
                }
            }
        }
    }

    /// Back to a fresh Find: no query, default options, no results (closing its pane).
    open func reset() {
        searchTask?.cancel(); searchTask = nil
        refreshTask?.cancel(); refreshTask = nil
        searchWillChange()
        clearSpellingSuggestion()
        activeSearchPlan = nil
        searchGeneration += 1
        queryText = ""
        isCaseSensitive = false
        isWholeWord = false
        isRegex = false
        symbolsOnly = false
        contentScope = .all
        changedFilesOnly = false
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
    }

    private func clearSpellingSuggestion() {
        suggestionTask?.cancel()
        suggestionTask = nil
        spellingSuggestion = nil
    }

    /// Looks for a misspelled workspace name after a plain search found nothing, and offers it
    /// only if searching for it with the same options and filters finds something.
    private func requestSpellingSuggestion(
        for query: SearchQuery,
        roots: [SearchRoot],
        openOverrides: [URL: String],
        tools: FindInFilesTools,
        generation: Int
    ) {
        suggestionTask?.cancel()
        suggestionTask = Task { @MainActor [weak self] in
            guard let suggestion = await WorkspaceNameIndex.shared.spellingSuggestion(
                for: query.pattern,
                caseSensitive: query.isCaseSensitive,
                roots: roots,
                respectGitignore: query.respectGitignore,
                gitExecutable: tools.gitExecutable,
                environment: tools.environment
            ), !Task.isCancelled else { return }
            var corrected = query
            corrected.pattern = suggestion
            var found = false
            for await event in WorkspaceSearchEngine.search(
                query: corrected,
                roots: roots,
                openFileOverrides: openOverrides,
                gitExecutable: tools.gitExecutable,
                environment: tools.environment,
                changedPaths: tools.changedPaths
            ) {
                if Task.isCancelled { return }
                if case .fileMatched = event { found = true; break }
            }
            guard found, !Task.isCancelled, let self, self.searchGeneration == generation, self.results.isEmpty else { return }
            self.spellingSuggestion = suggestion
        }
    }

    /// Replaces the query with the offered spelling and searches again.
    public func applySpellingSuggestion(in host: any FindInFilesHost) {
        guard let suggestion = spellingSuggestion else { return }
        queryText = suggestion
        scheduleSearch(in: host, immediate: true)
    }

    public func cancelSearch() {
        searchGeneration += 1
        searchTask?.cancel()
        searchTask = nil
        clearSpellingSuggestion()
        searchWillChange()
        isSearching = false
    }

    open func scheduleSearch(in host: any FindInFilesHost, immediate: Bool = false, refreshing: Bool = false) {
        searchGeneration += 1
        let generation = searchGeneration
        searchTask?.cancel()
        searchTask = nil
        searchWillChange()
        clearSpellingSuggestion()
        activeSearchPlan = nil
        errorMessage = nil

        if !refreshing {
            results = []
            summary = nil
            selectedMatchID = nil
        }
        let query = currentQuery
        guard !query.pattern.isEmpty else {
            isSearching = false
            filesScanned = 0
            lastExecutedQuery = nil
            return
        }

        let roots = host.searchRoots
        guard !roots.isEmpty else {
            isSearching = false
            filesScanned = 0
            return
        }

        lastExecutedQuery = query
        lastRoots = roots

        if !refreshing { searchDidStart(query, in: host) }

        searchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if !immediate {
                try? await Task.sleep(for: .milliseconds(90))
                guard !Task.isCancelled, self.searchGeneration == generation else { return }
            }

            self.isSearching = true
            self.filesScanned = 0
            if !refreshing {
                self.results = []
                self.summary = nil
                self.collapsedFiles = []
                self.selectedMatchID = nil
            }

            let openOverrides = host.dirtyBufferTexts
            self.lastOverrides = openOverrides
            let tools = await host.findInFilesTools(changedFilesOnly: query.changedFilesOnly)
            guard !Task.isCancelled, self.searchGeneration == generation else { return }

            let stream = WorkspaceSearchEngine.search(
                query: query,
                roots: roots,
                openFileOverrides: openOverrides,
                gitExecutable: tools.gitExecutable,
                environment: tools.environment,
                changedPaths: tools.changedPaths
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
                    if !refreshing && (!flushedFirst || pending.count >= 16 || elapsedMs >= 32) {
                        flushedFirst = true
                        flushPending()
                    }
                case .progress(let scanned):
                    self.filesScanned = scanned
                case .finished(let summary):
                    if refreshing { self.swapResults(pending) }
                    else { flushPending() }
                    self.isSearching = false
                    self.filesScanned = summary.filesScanned
                    self.summary = summary
                    if self.results.isEmpty && !query.isRegex {
                        self.requestSpellingSuggestion(for: query, roots: roots, openOverrides: openOverrides, tools: tools, generation: generation)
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
    public func optionsChanged(in host: any FindInFilesHost) {
        guard currentQuery != lastExecutedQuery else { return }
        scheduleSearch(in: host, immediate: true)
    }

    private func swapResults(_ pending: [SearchFileResult]) {
        (results, selectedMatchID) = SearchTarget.refreshed(pending, replacing: results,
                                                            selected: selectedMatchID, collapsed: collapsedFiles)
    }

    public func filesChanged(in host: any FindInFilesHost) {
        guard !queryText.isEmpty else { return }
        refreshTask?.cancel()
        guard host.isFindInFilesShown else {
            cancelSearch()
            results = []
            summary = nil
            selectedMatchID = nil
            return
        }

        // Coalesce filesystem bursts without cancelling a search that is still streaming.
        let generation = searchGeneration
        refreshTask = Task { [weak self, weak host, searchTask] in
            do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
            await searchTask?.value
            guard !Task.isCancelled, let self, let host, self.searchGeneration == generation else { return }
            if let plan = self.activeSearchPlan {
                self.executeSearchPlan(plan, in: host, refreshing: true)
            } else {
                self.scheduleSearch(in: host, immediate: true, refreshing: true)
            }
        }
    }

    /// Brings results up to date when Find is shown again, keeping the place in the list when only
    /// unsaved edits changed.
    public func refreshIfNeeded(in host: any FindInFilesHost) {
        if let plan = activeSearchPlan {
            if !isSearching && summary == nil { executeSearchPlan(plan, in: host) }
            else if lastOverrides != host.dirtyBufferTexts { executeSearchPlan(plan, in: host, refreshing: true) }
        } else if !queryText.isEmpty && (lastExecutedQuery != currentQuery || lastRoots != host.searchRoots || (results.isEmpty && !isSearching && errorMessage == nil && summary == nil)) {
            scheduleSearch(in: host, immediate: true)
        } else if !queryText.isEmpty && lastOverrides != host.dirtyBufferTexts {
            scheduleSearch(in: host, immediate: true, refreshing: !results.isEmpty)
        }
    }
}
