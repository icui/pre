import EditorCore
import SwiftUI
#if os(iOS)
import GameController
#endif

/// Row sizes: compact for the pointer, tall enough to touch on iPad.
private enum FindMetrics {
    #if os(iOS)
    static let fileName: Font = .callout.weight(.semibold)
    static let directory: Font = .footnote
    static let line: Font = .system(.footnote, design: .monospaced)
    static let preview: Font = .system(.footnote, design: .monospaced)
    static let previewMatch: Font = .system(.footnote, design: .monospaced, weight: .semibold)
    static let icon: CGFloat = 15
    static let rowHeight: CGFloat = 32
    static let headerHeight: CGFloat = 32
    static let lineColumn: CGFloat = 42
    static let filterField: CGFloat = 26
    #else
    static let fileName: Font = .system(size: 12.5, weight: .semibold)
    static let directory: Font = .system(size: 11.5)
    static let line: Font = .system(size: 11, design: .monospaced)
    static let preview: Font = .system(size: 12, design: .monospaced)
    static let previewMatch: Font = .system(size: 12, weight: .semibold, design: .monospaced)
    static let icon: CGFloat = 13
    static let rowHeight: CGFloat = 20
    static let headerHeight: CGFloat = 16
    static let lineColumn: CGFloat = 36
    static let filterField: CGFloat = 18
    #endif
}

/// The band behind the filters and errors. iPad's secondary background is darker than a pane.
private struct FindBandBackground: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        content.background(.fill.quaternary)
        #else
        content.background(.background.secondary)
        #endif
    }
}

// MARK: - Header Controls

/// Progress while a search runs, then how many matches it found.
public struct FindStatusLabel: View {
    @ObservedObject var state: FindInFilesState

    public init(state: FindInFilesState) { self.state = state }

    public var body: some View {
        HStack(spacing: 6) {
            if state.isSearching {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.75)
                if state.totalMatches > 0 {
                    Text("\(state.totalMatches) in \(state.results.count) files…")
                } else if state.filesScanned > 0 {
                    Text("\(state.filesScanned) files…")
                }
            } else if let summary = state.summary, !state.queryText.isEmpty {
                Text(summary.statusLabel)
                    .accessibilityIdentifier("PreFindStatusLabel")
            }
        }
        .font(.caption)
        .foregroundStyle(.paneSecondary)
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
    }
}

public struct FindRefreshButton: View {
    @ObservedObject var state: FindInFilesState
    let host: any FindInFilesHost

    public init(state: FindInFilesState, host: any FindInFilesHost) {
        self.state = state
        self.host = host
    }

    public var body: some View {
        PaneHeaderButton("Refresh Search", systemImage: "arrow.clockwise") {
            state.scheduleSearch(in: host, immediate: true)
        }
        .disabled(state.queryText.isEmpty || host.searchRoots.isEmpty)
    }
}

// MARK: - Content

/// Find in Files below its header, on Mac and iPad: the search field and options, file filters,
/// and matches grouped by file. Each app adds its own menus to the rows.
public struct FindInFilesContent<Accessory: View, Banners: View, FileHeader: View, MatchRow: View>: View {
    @ObservedObject var state: FindInFilesState
    let host: any FindInFilesHost
    /// Nil with no folder open.
    let projectName: String?
    let referenceCount: Int
    let canAutoFocus: Bool
    let open: (SearchFileResult, SearchMatch, LinkPlacement) -> Void
    let escape: () -> Void
    let accessory: Accessory
    let banners: Banners
    let fileHeader: (SearchFileResult, FindFileGroupHeader) -> FileHeader
    let matchRow: (SearchFileResult, SearchMatch, FindMatchRow) -> MatchRow
    @Environment(\.isOccludedByPopup) private var isOccluded

    public init(
        state: FindInFilesState,
        host: any FindInFilesHost,
        projectName: String?,
        referenceCount: Int = 0,
        canAutoFocus: Bool = true,
        open: @escaping (SearchFileResult, SearchMatch, LinkPlacement) -> Void,
        escape: @escaping () -> Void,
        @ViewBuilder accessory: () -> Accessory = { EmptyView() },
        @ViewBuilder banners: () -> Banners = { EmptyView() },
        @ViewBuilder fileHeader: @escaping (SearchFileResult, FindFileGroupHeader) -> FileHeader,
        @ViewBuilder matchRow: @escaping (SearchFileResult, SearchMatch, FindMatchRow) -> MatchRow
    ) {
        self.state = state
        self.host = host
        self.projectName = projectName
        self.referenceCount = referenceCount
        self.canAutoFocus = canAutoFocus
        self.open = open
        self.escape = escape
        self.accessory = accessory()
        self.banners = banners()
        self.fileHeader = fileHeader
        self.matchRow = matchRow
    }

    public var body: some View {
        VStack(spacing: 0) {
            searchBar
            if state.showFilters {
                Divider()
                filterBar
            }
            banners
            if let errorMessage = state.errorMessage {
                Divider()
                errorBanner(errorMessage)
            }
            Divider()
            resultsArea
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { state.refreshIfNeeded(in: host) }
        .onChange(of: host.searchRoots) { state.refreshIfNeeded(in: host) }
        .onChange(of: state.isCaseSensitive) { state.optionsChanged(in: host) }
        .onChange(of: state.isWholeWord) { state.optionsChanged(in: host) }
        .onChange(of: state.isRegex) { state.optionsChanged(in: host) }
        .onChange(of: state.symbolsOnly) { state.optionsChanged(in: host) }
        .onChange(of: state.contentScope) { state.optionsChanged(in: host) }
        .onChange(of: state.changedFilesOnly) { state.optionsChanged(in: host) }
        .onChange(of: state.respectGitignore) { state.optionsChanged(in: host) }
    }

    // MARK: Search Controls

    private var searchBar: some View {
        Group {
            #if os(iOS)
            // The touch-sized options move below the field in a narrow pane. The clear button
            // keeps its space while hidden, so typing doesn't move them.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    queryField
                    clearButton.opacity(state.queryText.isEmpty ? 0 : 1).disabled(state.queryText.isEmpty)
                    optionButtons
                    filterButton
                }
                VStack(spacing: 4) {
                    HStack(spacing: 6) {
                        queryField
                        clearButton.opacity(state.queryText.isEmpty ? 0 : 1).disabled(state.queryText.isEmpty)
                    }
                    HStack(spacing: 6) {
                        optionButtons
                        Spacer(minLength: 0)
                        filterButton
                    }
                }
            }
            #else
            HStack(spacing: 6) {
                queryField
                if !state.queryText.isEmpty { clearButton }
                accessory
                optionButtons
                filterButton
            }
            #endif
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var queryField: some View {
        Image(systemName: "magnifyingglass")
            .font(.system(size: 13))
            .foregroundStyle(.paneSecondary)

        FindSearchField(
            text: $state.queryText,
            placeholder: projectName == nil ? "Open a folder to search…" : "Find in files…",
            focusRequest: state.focusRequest,
            canAutoFocus: canAutoFocus && !isOccluded,
            accessibilityID: "PreFindQueryField",
            onTextChanged: { state.scheduleSearch(in: host) },
            onSubmit: submit,
            onEscape: escape,
            onMoveDown: { state.selectNextMatch() },
            onMoveUp: { state.selectPreviousMatch() }
        )
        // A fixed ideal width, so typing never changes which arrangement fits.
        .frame(minWidth: 100, idealWidth: 100, maxWidth: .infinity, minHeight: 22, maxHeight: 22)
    }

    private var clearButton: some View {
        Button {
            state.queryText = ""
            state.scheduleSearch(in: host, immediate: true)
            state.focusRequest += 1
        } label: {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(.paneTertiary)
                #if os(iOS)
                .frame(width: 28, height: 32)
                .contentShape(Rectangle())
                #endif
        }
        .buttonStyle(.plain)
        .help("Clear Search")
        .accessibilityLabel("Clear Search")
    }

    private var optionButtons: some View {
        HStack(spacing: 2) {
            FindOptionButton(label: "Aa", help: "Match Case", isOn: $state.isCaseSensitive,
                             accessibilityID: "PreFindCaseToggle")
            FindOptionButton(label: "ab", help: "Match Whole Word", isOn: $state.isWholeWord, underlined: true,
                             accessibilityID: "PreFindWholeWordToggle")
            FindOptionButton(label: ".*", help: "Use Regular Expression", isOn: $state.isRegex,
                             accessibilityID: "PreFindRegexToggle")
            FindOptionButton(label: "ƒ", help: "Match Symbol Declarations Only", isOn: $state.symbolsOnly,
                             accessibilityID: "PreFindSymbolsToggle")
        }
    }

    private var filterButton: some View {
        Button {
            state.showFilters.toggle()
        } label: {
            if state.hasActiveFilters || state.showFilters {
                Image(systemName: state.hasActiveFilters
                      ? "line.3.horizontal.decrease.circle.fill"
                      : "line.3.horizontal.decrease.circle")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.accentColor)
            } else {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .font(.system(size: 14))
            }
        }
        .buttonStyle(FlatToolbarButtonStyle())
        .help(state.showFilters ? "Hide File Filters" : "Show File Filters (Include / Exclude / .gitignore)")
        .accessibilityLabel("Toggle File Filters")
        .accessibilityIdentifier("PreFindFilterToggle")
    }

    private var filterBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { globFields }
                VStack(spacing: 6) { globFields }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    filterOptions
                    Spacer(minLength: 0)
                    clearFiltersButton
                }
                VStack(alignment: .leading, spacing: 8) {
                    filterOptions
                    clearFiltersButton
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(FindBandBackground())
    }

    @ViewBuilder private var globFields: some View {
        globField("Include", text: $state.includeGlobsText, placeholder: "e.g. *.swift, Sources/**", id: "PreFindIncludeField")
        globField("Exclude", text: $state.excludeGlobsText, placeholder: "e.g. Tests/**, *.json", id: "PreFindExcludeField")
    }

    private func globField(_ title: String, text: Binding<String>, placeholder: String, id: String) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.paneSecondary)
                .frame(width: 48, alignment: .trailing)
            FindSearchField(
                text: text,
                placeholder: placeholder,
                focusRequest: 0,
                accessibilityID: id,
                onTextChanged: { state.scheduleSearch(in: host) },
                onSubmit: { state.scheduleSearch(in: host, immediate: true) },
                onEscape: escape
            )
            // A fixed ideal width, so typing never changes which arrangement fits.
            .frame(minWidth: 120, idealWidth: 120, maxWidth: .infinity, minHeight: FindMetrics.filterField, maxHeight: FindMetrics.filterField)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.fill.quaternary))
        }
    }

    @ViewBuilder private var filterOptions: some View {
        Picker("Scope", selection: $state.contentScope) {
            ForEach(SearchContentScope.allCases, id: \.self) { scope in
                Text(scope.displayName).tag(scope)
            }
        }
        .pickerStyle(.menu)
        .controlSize(.small)
        .labelsHidden()
        #if os(iOS)
        .fixedSize()
        #else
        .frame(width: 96)
        #endif
        .help("Filter by file category (All, Code, Tests, Docs)")
        .accessibilityLabel("Content Scope")
        .accessibilityIdentifier("PreFindContentScopePicker")

        // Stays while it is on, so it can always be turned off.
        if host.canFilterChangedFiles || state.changedFilesOnly {
            filterSwitch("Changed Files Only", isOn: $state.changedFilesOnly)
                .help("Search only files with uncommitted Git changes, including new files")
                .accessibilityIdentifier("PreFindChangedFilesToggle")
        }

        filterSwitch("Respect .gitignore", isOn: $state.respectGitignore)
            .accessibilityIdentifier("PreFindGitignoreToggle")
    }

    private func filterSwitch(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(title, isOn: isOn)
            .toggleStyle(.switch)
            .controlSize(.mini)
            .font(.caption)
            .fixedSize()
    }

    @ViewBuilder private var clearFiltersButton: some View {
        if state.hasActiveFilters {
            Button("Clear Filters") { state.clearFilters(in: host) }
                #if os(iOS)
                .buttonStyle(.borderless)
                #else
                .buttonStyle(.link)
                #endif
                .font(.caption)
                .fixedSize()
        }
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
        .modifier(FindBandBackground())
        .accessibilityIdentifier("PreFindErrorBanner")
    }

    // MARK: Results

    @ViewBuilder
    private var resultsArea: some View {
        if projectName == nil {
            ContentUnavailableView(
                "No Folder Open",
                systemImage: "magnifyingglass.circle",
                description: Text("Open a folder to search its files.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if state.queryText.isEmpty {
            ContentUnavailableView(
                "Find in Files",
                systemImage: "magnifyingglass.circle",
                description: Text(emptyDescription)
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
                if let suggestion = state.spellingSuggestion {
                    Button("Search for “\(suggestion)”") {
                        state.applySpellingSuggestion(in: host)
                    }
                    .accessibilityIdentifier("PreFindSpellingSuggestion")
                }
                if state.hasActiveFilters {
                    Button("Clear Filters") {
                        state.clearFilters(in: host)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            resultsList
        }
    }

    private var resultsList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(state.results) { file in
                        let isCollapsed = state.collapsedFiles.contains(file.fileURL)
                        fileHeader(file, FindFileGroupHeader(
                            file: file,
                            isCollapsed: isCollapsed,
                            showRootLabel: referenceCount > 0,
                            onToggle: { state.toggleFileCollapsed(file.fileURL) }
                        ))

                        if !isCollapsed {
                            ForEach(file.matches) { match in
                                let rowID = state.matchRowID(file: file, match: match)
                                matchRow(file, match, FindMatchRow(
                                    file: file,
                                    match: match,
                                    isSelected: state.selectedMatchID == rowID,
                                    onOpen: { placement in
                                        state.selectedMatchID = rowID
                                        open(file, match, placement)
                                    }
                                ))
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

    private var emptyDescription: String {
        let project = projectName ?? "workspace"
        let scope = referenceCount == 0
            ? project
            : "\(project) and \(referenceCount) reference \(referenceCount == 1 ? "folder" : "folders")"
        #if os(iOS)
        return "Search across \(scope). Tap a match to open it, or touch and hold for more."
        #else
        return "Search across \(scope). Press Return to open a match as a popup, or Option-click to open it in a pane."
        #endif
    }

    private var noResultsDescription: String {
        var notes: [String] = []
        if state.changedFilesOnly { notes.append("changed files only") }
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

    private func submit() {
        #if os(iOS)
        // Search on the on-screen keyboard puts it away to show the results.
        if GCKeyboard.coalesced == nil {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            return
        }
        #endif
        if let target = state.selectedTarget(), !state.isSearching {
            open(target.file, target.match, .forClick)
        } else if state.selectedMatchID != nil, !state.isSearching {
            // The selected match is in a collapsed file: choose one that shows instead of opening it.
            state.selectNextMatch()
        } else {
            state.scheduleSearch(in: host, immediate: true)
        }
    }
}

// MARK: - File Group Header & Match Rows

public struct FindFileGroupHeader: View {
    let file: SearchFileResult
    let isCollapsed: Bool
    let showRootLabel: Bool
    let onToggle: () -> Void
    @StateObject private var hover = HoverState()

    public var body: some View {
        HStack(spacing: 6) {
            Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.paneSecondary)
                .frame(width: 12)

            FileTypeIconView(fileName: file.fileName, size: FindMetrics.icon, fallbackFileSymbol: "doc.text")
                .foregroundStyle(.paneSecondary)

            Text(file.fileName)
                .font(FindMetrics.fileName)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .layoutPriority(1)

            if let dir = file.relativeDirectory {
                Text(dir)
                    .font(FindMetrics.directory)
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
        .frame(minHeight: FindMetrics.headerHeight)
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
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isCollapsed ? "Collapsed" : "Expanded")
    }
}

public struct FindMatchRow: View {
    let file: SearchFileResult
    let match: SearchMatch
    let isSelected: Bool
    let onOpen: (LinkPlacement) -> Void
    @StateObject private var hover = HoverState()

    public var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Text("\(match.line)")
                    .font(FindMetrics.line)
                    .monospacedDigit()
                    .foregroundStyle(.paneTertiary)
                    .lineLimit(1)
                    .frame(minWidth: FindMetrics.lineColumn, alignment: .trailing)

                Text(highlightedPreview)
                    .font(FindMetrics.preview)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { onOpen(.forClick) }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(file.fileName), line \(match.line): \(match.previewText)")
            .accessibilityAddTraits(.isButton)

            #if os(macOS)
            if hover.isHovering || isSelected {
                HStack(spacing: 4) {
                    quickOpenButton(symbol: "rectangle", help: "Open Match in Pane (⌥-Click)",
                                    label: "Open Match in Pane", placement: .pane)
                    quickOpenButton(symbol: "rectangle.split.2x1", help: "Open Match to the Right (⌘-Click)",
                                    label: "Open Match to the Right", placement: .split(.right))
                }
            }
            #endif
        }
        .frame(height: FindMetrics.rowHeight)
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
    }

    #if os(macOS)
    private func quickOpenButton(symbol: String, help: String, label: String, placement: LinkPlacement) -> some View {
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
    #endif

    private var highlightedPreview: AttributedString {
        var attributed = AttributedString(match.previewText)
        let range = NSRange(location: match.previewMatchStart, length: match.previewMatchLength)
        if range.location >= 0, range.length > 0, let found = Range(range, in: match.previewText),
           let highlighted = Range(found, in: attributed) {
            attributed[highlighted].backgroundColor = Color.findHighlight.opacity(0.45)
            attributed[highlighted].font = FindMetrics.previewMatch
        }
        return attributed
    }
}
