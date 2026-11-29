import EditorCore
import SwiftUI

/// Sidebar categories in the in-window Settings view.
enum SettingsCategory: String, CaseIterable, Identifiable {
    case general
    case editor
    case keyboard
    case environment
    case agents

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .editor: "Editor"
        case .keyboard: "Keyboard"
        case .environment: "Environment"
        case .agents: "Agents"
        }
    }

    var symbolName: String {
        switch self {
        case .general: "gearshape"
        case .editor: "text.alignleft"
        case .keyboard: "keyboard"
        case .environment: "terminal"
        case .agents: "cpu"
        }
    }

    static func category(for section: SettingSection) -> SettingsCategory {
        switch section {
        case .workspace, .intelligence: return .general
        case .editor: return .editor
        case .keyboard: return .keyboard
        case .environment: return .environment
        case .agents: return .agents
        default: return .general
        }
    }
}

/// Per-window UI state for the Settings smart entry (selected category, scope, search query,
/// and optional highlighted setting key for Step 16 AFM3 natural-language setting proposals).
@MainActor
final class SettingsViewState: ObservableObject {
    @Published var selectedCategory: SettingsCategory = .general
    @Published var scope: SettingsLayerKind = .global
    @Published var searchQuery: String = ""
    /// Optional setting key to scroll to and highlight in the form (hook for Step 16 AFM3).
    @Published var highlightedKey: String?
    /// Optional model-proposed setting edit waiting for explicit user confirmation inside Settings.
    @Published var pendingProposal: ProposedSettingChange?
    /// Write error for this window's `.pre/settings.json` (e.g. refusing to overwrite malformed JSON).
    @Published var workspaceWriteError: String?

    private var clearHighlightTask: Task<Void, Never>?

    /// Back to a fresh Settings view (closing its view).
    func reset() {
        clearHighlightTask?.cancel()
        clearHighlightTask = nil
        selectedCategory = .general
        scope = .global
        searchQuery = ""
        highlightedKey = nil
        pendingProposal = nil
        workspaceWriteError = nil
    }

    func focus(key: String, in registry: SettingsRegistry) {
        if let descriptor = registry.descriptor(forKey: key) {
            selectedCategory = SettingsCategory.category(for: descriptor.section)
            searchQuery = ""
        }
        highlightedKey = key
        clearHighlightTask?.cancel()
        clearHighlightTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            if self?.highlightedKey == key {
                self?.highlightedKey = nil
            }
        }
    }

    func presentProposal(_ proposal: ProposedSettingChange, in registry: SettingsRegistry) {
        scope = proposal.scope
        pendingProposal = proposal
        focus(key: proposal.key, in: registry)
    }

    func dismissProposal() {
        pendingProposal = nil
    }
}

/// In-window Settings smart entry (`⌘,` / `Pre › Settings…`), presented as a popup by default
/// and expandable into a split view or pinnable in the sidebar.
///
/// Uses a two-column searchable layout (category list + filter on the left, grouped settings
/// on the right) that collapses to a compact top picker in narrow splits (`< 500 pt`), with a
/// `Global | Workspace` scope switcher so both `settings.json` layers can be edited in place.
struct SettingsView: View {
    @ObservedObject var window: WorkspaceWindowModel
    @ObservedObject var store: AppEnvironmentStore

    var body: some View {
        SettingsContent(
            window: window,
            state: window.settingsViewState,
            store: store,
            settings: .shared,
            syntax: .shared
        )
        .onAppear {
            store.startIfNeeded()
            if store.resolvedTools.isEmpty && !store.isCheckingTools {
                store.refreshTools()
            }
            if window.mainFolder == nil && window.settingsViewState.scope == .workspace {
                window.settingsViewState.scope = .global
            }
        }
        .onChange(of: window.mainFolder) {
            if window.mainFolder == nil && window.settingsViewState.scope == .workspace {
                window.settingsViewState.scope = .global
            }
        }
    }
}

/// Scope-aware editing facade passed to each setting control so every control works identically
/// in Global and Workspace scopes while enforcing `SettingScope` rules.
@MainActor
private struct SettingsEditContext {
    let scope: SettingsLayerKind
    let settings: SettingsManager
    let window: WorkspaceWindowModel
    let effective: ResolvedSettings
    let highlightedKey: String?
    let switchToGlobal: () -> Void

    var isActiveFileMalformed: Bool {
        switch scope {
        case .global: settings.globalLayer.isMalformed
        case .workspace: window.workspaceSettingsLayer?.isMalformed == true
        }
    }

    func isGlobalOnlyInWorkspace(_ descriptor: SettingDescriptor) -> Bool {
        scope == .workspace && descriptor.scope == .global
    }

    func isReadOnly(_ descriptor: SettingDescriptor) -> Bool {
        isActiveFileMalformed || isGlobalOnlyInWorkspace(descriptor)
    }

    func hasExplicitValue(forKey key: String) -> Bool {
        switch scope {
        case .global: settings.globalLayer.values[key] != nil
        case .workspace: window.workspaceSettingsLayer?.values[key] != nil
        }
    }

    func boolValue(for key: SettingKey<Bool>) -> Bool {
        switch scope {
        case .global: settings.globalResolved().bool(for: key)
        case .workspace: effective.bool(for: key)
        }
    }

    func intValue(for key: SettingKey<Int>) -> Int {
        switch scope {
        case .global: settings.globalResolved().int(for: key)
        case .workspace: effective.int(for: key)
        }
    }

    func doubleValue(for key: SettingKey<Double>) -> Double {
        switch scope {
        case .global: settings.globalResolved().double(for: key)
        case .workspace: effective.double(for: key)
        }
    }

    func stringValue(for key: SettingKey<String>) -> String {
        switch scope {
        case .global: settings.globalResolved().string(for: key)
        case .workspace: effective.string(for: key)
        }
    }

    func set(_ value: SettingValue?, forKey key: String) {
        switch scope {
        case .global: settings.setGlobal(value, forKey: key)
        case .workspace: settings.setWorkspace(value, forKey: key, in: window)
        }
    }

    func reset(key: String) {
        switch scope {
        case .global: settings.resetGlobal(key: key)
        case .workspace: settings.resetWorkspace(key: key, in: window)
        }
    }
}

private struct SettingsContent: View {
    @ObservedObject var window: WorkspaceWindowModel
    @ObservedObject var state: SettingsViewState
    @ObservedObject var store: AppEnvironmentStore
    @ObservedObject var settings: SettingsManager
    @ObservedObject var syntax: SyntaxPreferences

    private var activeScope: SettingsLayerKind {
        window.mainFolder == nil ? .global : state.scope
    }

    private var editContext: SettingsEditContext {
        SettingsEditContext(
            scope: activeScope,
            settings: settings,
            window: window,
            effective: window.settings,
            highlightedKey: state.highlightedKey,
            switchToGlobal: { state.scope = .global }
        )
    }

    private var trimmedQuery: String {
        state.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearching: Bool { !trimmedQuery.isEmpty }

    private var activeFileURL: URL {
        if activeScope == .workspace, let mainFolder = window.mainFolder {
            return SettingsFile.workspaceURL(mainFolder: mainFolder)
        }
        return settings.globalURL
    }

    private var activeWriteError: String? {
        activeScope == .workspace ? state.workspaceWriteError : settings.writeError
    }

    private var activeDiagnostics: [SettingsDiagnostic] {
        switch activeScope {
        case .global: settings.globalLayer.diagnostics
        case .workspace: window.workspaceSettingsLayer?.diagnostics ?? []
        }
    }

    private var allProblems: [String] {
        var list = window.settings.problemMessages
        if let err = settings.writeError, !list.contains(err) {
            list.insert(err, at: 0)
        }
        if let err = state.workspaceWriteError, !list.contains(err) {
            list.insert(err, at: 0)
        }
        return list
    }

    var body: some View {
        GeometryReader { proxy in
            if proxy.size.width >= 500 {
                HStack(spacing: 0) {
                    sidebarColumn
                        .frame(width: 178)
                    Divider()
                    detailPane
                }
            } else {
                VStack(spacing: 0) {
                    compactNavigationBar
                    Divider()
                    detailPane
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("PreSettingsView")
    }

    private func settingProposalBanner(_ proposal: ProposedSettingChange) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 13))
                .foregroundStyle(.paneSecondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Proposed Change · \(proposal.scope == .workspace ? "Workspace" : "Global")")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                Text("\(proposal.title): \(proposal.currentDisplayValue) → \(proposal.proposedDisplayValue)")
                    .font(.caption)
                    .foregroundStyle(.primary)
                if !proposal.reason.isEmpty {
                    Text(proposal.reason)
                        .font(.caption2)
                        .foregroundStyle(.paneSecondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            Button("Cancel") {
                state.dismissProposal()
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            .accessibilityIdentifier("PreSettingProposalCancelButton")

            Button("Apply") {
                switch proposal.scope {
                case .global:
                    settings.setGlobal(proposal.proposedValue, forKey: proposal.key)
                case .workspace:
                    settings.setWorkspace(proposal.proposedValue, forKey: proposal.key, in: window)
                }
                state.dismissProposal()
                state.focus(key: proposal.key, in: settings.registry)
            }
            .controlSize(.small)
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("PreSettingProposalApplyButton")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .paneCardSurface(cornerRadius: 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("PreSettingProposalBanner")
    }

    // MARK: - Left Category Column (Wide)

    private var sidebarColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            searchField
                .padding(.horizontal, 10)
                .padding(.top, 10)
                .padding(.bottom, 8)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(SettingsCategory.allCases) { category in
                        categoryRow(category)
                    }
                }
                .padding(.horizontal, 8)
            }

            Spacer(minLength: 8)

            Divider()

            VStack(alignment: .leading, spacing: 2) {
                Text(activeScope == .workspace ? "Workspace file" : "Global file")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.paneSecondary)
                Text(shortFilePath)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.paneTertiary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            .help(activeFileURL.path)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
    }

    private func categoryRow(_ category: SettingsCategory) -> some View {
        let isSelected = !isSearching && state.selectedCategory == category
        let count = isSearching ? matchCount(in: category) : 0
        let hasProblem = category == .general && !allProblems.isEmpty

        return Button {
            state.selectedCategory = category
            if isSearching {
                state.searchQuery = ""
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: category.symbolName)
                    .font(.system(size: 13))
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .frame(width: 18)
                Text(category.title)
                    .font(.callout)
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if isSearching && count > 0 {
                    Text("\(count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.paneSecondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                } else if hasProblem {
                    Circle()
                        .fill(.orange)
                        .frame(width: 6, height: 6)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("PreSettingsCategory_\(category.rawValue)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - Narrow Header Fallback (< 500 pt)

    private var compactNavigationBar: some View {
        VStack(spacing: 8) {
            searchField
            if !isSearching {
                ScrollView(.horizontal, showsIndicators: false) {
                    CardHeaderCapsule(accessibilityLabel: "Settings category") {
                        ForEach(SettingsCategory.allCases) { category in
                            ToolbarTextSegment(
                                title: category.title,
                                isSelected: state.selectedCategory == category,
                                helpText: "Show \(category.title) settings"
                            ) {
                                state.selectedCategory = category
                            }
                            .accessibilityIdentifier("PreSettingsCategory_\(category.rawValue)")
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var searchField: some View {
        PaneSearchField(placeholder: "Filter settings…", text: $state.searchQuery,
                        accessibilityID: "PreSettingsSearchField")
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .paneInputSurface(cornerRadius: 6)
    }

    // MARK: - Right Detail Form

    private var detailPane: some View {
        ScrollViewReader { scrollProxy in
            VStack(spacing: 0) {
                if let proposal = state.pendingProposal {
                    settingProposalBanner(proposal)
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                        .padding(.bottom, 4)
                }
                Group {
                    if isSearching {
                        searchResultsContent
                    } else {
                        Form {
                            malformedBannerIfNeeded
                            categorySections(for: state.selectedCategory)
                        }
                        .formStyle(.grouped)
                        .scrollContentBackground(.hidden)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear {
                if let key = state.highlightedKey {
                    DispatchQueue.main.async {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            scrollProxy.scrollTo(key, anchor: .center)
                        }
                    }
                }
            }
            .onChange(of: state.highlightedKey) {
                if let key = state.highlightedKey {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        scrollProxy.scrollTo(key, anchor: .center)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var searchResultsContent: some View {
        let matchedCategories = SettingsCategory.allCases.filter { matchCount(in: $0) > 0 }
        if matchedCategories.isEmpty {
            ContentUnavailableView.search(text: trimmedQuery)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Form {
                malformedBannerIfNeeded
                ForEach(matchedCategories) { category in
                    categorySections(for: category, filtering: true)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
    }

    @ViewBuilder
    private func categorySections(for category: SettingsCategory, filtering: Bool = false) -> some View {
        switch category {
        case .general:
            generalSections(filtering: filtering)
        case .editor:
            editorSections(filtering: filtering)
        case .keyboard:
            keyboardSections(filtering: filtering)
        case .environment:
            environmentSections(filtering: filtering)
        case .agents:
            agentsSections(filtering: filtering)
        }
    }

    // MARK: - Keyboard Category

    @ViewBuilder
    private func keyboardSections(filtering: Bool) -> some View {
        if !filtering || matches(key: .terminalOptionAsMeta) {
            Section("Terminal") {
                SettingToggleRow(key: .terminalOptionAsMeta, context: editContext)
            }
        }
        Section {
            HStack {
                Text("Shortcuts apply in every window. A shortcut for a specific place (Text Editor, Terminal…) wins over one for Everywhere, and yours win over the built-in ones.")
                    .font(.callout)
                    .foregroundStyle(.paneSecondary)
                Spacer()
                Button("Open JSON") { settings.openGlobalSettings(in: window) }
            }
        }
        if let descriptor = settings.registry.descriptor(forKey: "commands.keybindings") {
            KeyboardShortcutsSections(settings: settings, query: filtering ? trimmedQuery : "")
                .disabled(editContext.isReadOnly(descriptor))
        }
    }

    @ViewBuilder
    private var groupOrderControls: some View {
        let context = editContext
        let key = SettingKey.sidebarGroupOrder.rawValue
        let resolved = context.scope == .global ? settings.globalResolved() : context.effective
        let groups = DynamicSidebarGroup.normalized(resolved.stringArray(for: .sidebarGroupOrder))
        if let descriptor = settings.registry.descriptor(forKey: key) {
            ForEach(groups.indices, id: \.self) { index in
                HStack {
                    Text(groups[index].rawValue)
                    Spacer()
                    ForEach([-1, 1], id: \.self) { offset in
                        Button {
                            var reordered = groups
                            reordered.swapAt(index, index + offset)
                            context.set(.array(reordered.map { .string($0.rawValue) }), forKey: key)
                        } label: {
                            Image(systemName: offset < 0 ? "chevron.up" : "chevron.down")
                        }
                        .accessibilityLabel("Move \(groups[index].rawValue) \(offset < 0 ? "up" : "down")")
                        .disabled(!groups.indices.contains(index + offset))
                    }
                }
                .disabled(context.isReadOnly(descriptor))
            }
            if context.hasExplicitValue(forKey: key) {
                Button("Reset Group Order") { context.reset(key: key) }
                    .disabled(context.isReadOnly(descriptor))
            }
        }
    }

    // MARK: - General Category

    @ViewBuilder
    private func generalSections(filtering: Bool) -> some View {
        if !filtering || matches(key: .sidebarOrder) || matches(key: .sidebarGroupOrder)
            || matches(key: .sidebarFileLimit) || matches(key: .sidebarFolderLimit) || matches(key: .sidebarHistoryLimit)
            || matches(key: .sidebarCommitLimit) || matches(key: .sidebarChatLimit) {
            Section("Sidebar") {
                SettingEnumPickerRow(key: .sidebarOrder, context: editContext)
                if editContext.stringValue(for: .sidebarOrder) == DynamicSidebarMode.custom.rawValue {
                    groupOrderControls
                }
                SettingIntStepperRow(key: .sidebarFileLimit, unitSingular: "file", unitPlural: "files",
                    range: -1...20, context: editContext, unlimitedValue: -1)
                SettingIntStepperRow(key: .sidebarFolderLimit, unitSingular: "folder", unitPlural: "folders",
                    range: -1...20, context: editContext, unlimitedValue: -1)
                SettingIntStepperRow(key: .sidebarHistoryLimit, unitSingular: "terminal", unitPlural: "terminals",
                    range: -1...100, context: editContext, unlimitedValue: -1)
                SettingIntStepperRow(key: .sidebarCommitLimit, unitSingular: "commit", unitPlural: "commits",
                    range: 0...SettingKey.loadedCommitCount, context: editContext)
                SettingIntStepperRow(key: .sidebarChatLimit, unitSingular: "chat", unitPlural: "chats",
                    range: -1...100, context: editContext, unlimitedValue: -1)
            }
        }
        let showKeepPreOutOfGit = !filtering || matches(key: .workspaceKeepPreOutOfGit)
        let showFindOpenResultIn = !filtering || matches(key: .findOpenResultIn)
        if showKeepPreOutOfGit || showFindOpenResultIn {
            Section("Workspace") {
                if showKeepPreOutOfGit {
                    SettingToggleRow(
                        key: .workspaceKeepPreOutOfGit,
                        context: editContext
                    )
                }
                if showFindOpenResultIn {
                    SettingEnumPickerRow(
                        key: .findOpenResultIn,
                        context: editContext
                    )
                }
            }
        }


        let showIntelligenceEnabled = !filtering || matches(key: .intelligenceEnabled)
        let showIntentAutoTrigger = !filtering || matches(key: .intelligenceIntentAutoTrigger)
        if showIntelligenceEnabled || showIntentAutoTrigger {
            Section("On-Device Intelligence") {
                if showIntelligenceEnabled {
                    SettingToggleRow(
                        key: .intelligenceEnabled,
                        context: editContext
                    )
                }
                if showIntentAutoTrigger {
                    SettingToggleRow(
                        key: .intelligenceIntentAutoTrigger,
                        context: editContext
                    )
                }
                if showIntelligenceEnabled {
                    let availability = window.intelligenceAvailability
                    LabeledContent("Model Status") {
                        Text(availability.statusSummary)
                            .font(.caption)
                            .foregroundStyle(.paneSecondary)
                            .accessibilityIdentifier("PreIntelligenceStatusLabel")
                    }
                }
            }
        }

        if !filtering {
            Section("Settings Files") {
                LabeledContent("Global Settings") {
                    HStack(spacing: 8) {
                        Button("Open Global Settings") {
                            settings.openGlobalSettings(in: window)
                        }
                        .controlSize(.small)
                        .accessibilityIdentifier("PreOpenGlobalSettingsButton")

                        Button("Reveal in Finder") {
                            settings.revealGlobalSettingsInFinder()
                        }
                        .controlSize(.small)
                    }
                }

                Text(settings.globalURL.path)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.paneSecondary)
                    .popupSafeTextSelection()
                    .lineLimit(2)
                    .truncationMode(.middle)

                if let mainFolder = window.mainFolder {
                    let workspaceURL = SettingsFile.workspaceURL(mainFolder: mainFolder)
                    LabeledContent("Workspace Settings") {
                        HStack(spacing: 8) {
                            Button("Open Workspace Settings") {
                                settings.openWorkspaceSettings(in: window)
                            }
                            .controlSize(.small)
                            .accessibilityIdentifier("PreOpenWorkspaceSettingsButton")

                            Button("Reveal in Finder") {
                                settings.revealWorkspaceSettingsInFinder(in: window)
                            }
                            .controlSize(.small)
                        }
                    }
                    Text(workspaceURL.path)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.paneSecondary)
                        .popupSafeTextSelection()
                        .lineLimit(2)
                        .truncationMode(.middle)
                } else {
                    LabeledContent("Workspace Settings") {
                        Text("Open a folder to edit .pre/settings.json")
                            .font(.caption)
                            .foregroundStyle(.paneSecondary)
                    }
                }
            }

            workspaceOverridesSection

            if !allProblems.isEmpty {
                Section("Settings Diagnostics") {
                    ScrollView {
                        Text(allProblems.joined(separator: "\n"))
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.paneSecondary)
                            .popupSafeTextSelection()
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 96)
                    .accessibilityIdentifier("PreSettingsDiagnosticsText")
                }
            }
        }
    }

    @ViewBuilder
    private var workspaceOverridesSection: some View {
        let overrides = window.settings.workspaceOverrides
        let langOverrides = window.settings.workspaceLanguageOverrides
        if let mainFolder = window.mainFolder, (!overrides.isEmpty || !langOverrides.isEmpty) {
            Section {
                ForEach(overrides) { item in
                    LabeledContent {
                        HStack(spacing: 8) {
                            Text(item.descriptor.format(item.value))
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(.paneSecondary)
                            Button("Reset") {
                                settings.resetWorkspace(key: item.descriptor.key, in: window)
                            }
                            .controlSize(.small)
                            .disabled(window.workspaceSettingsLayer?.isMalformed == true)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.descriptor.title)
                            Text(item.descriptor.key)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.paneSecondary)
                        }
                    }
                }
                ForEach(langOverrides) { item in
                    LabeledContent {
                        Text(item.descriptor.format(item.value))
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(.paneSecondary)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("[\(item.language)] · \(item.descriptor.title)")
                            Text(item.descriptor.key)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.paneSecondary)
                        }
                    }
                }
            } header: {
                HStack {
                    Text("Workspace Overrides — \(mainFolder.lastPathComponent)")
                    Spacer()
                    if activeScope == .global {
                        Button("Edit in Workspace") {
                            state.scope = .workspace
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    // MARK: - Editor Category

    @ViewBuilder
    private func editorSections(filtering: Bool) -> some View {
        let showTheme = !filtering || matches(key: .editorTheme)
        let showFontFamily = !filtering || matches(key: .editorFontFamily)
        let showFontSize = !filtering || matches(key: .editorFontSize)
        if showTheme || showFontFamily || showFontSize {
            Section("Appearance") {
                if showTheme {
                    themePickerRow
                }
                if showFontFamily {
                    SettingTextRow(
                        key: .editorFontFamily,
                        context: editContext,
                        accessibilityID: "PreEditorFontFamilyField"
                    )
                }
                if showFontSize {
                    SettingDoubleStepperRow(
                        key: .editorFontSize,
                        unit: "pt",
                        range: 8...72,
                        step: 1,
                        context: editContext,
                        accessibilityID: "PreEditorFontSizeStepper"
                    )
                }
            }
        }

        let showTabSize = !filtering || matches(key: .editorTabSize)
        let showInsertSpaces = !filtering || matches(key: .editorInsertSpaces)
        let showWordWrap = !filtering || matches(key: .editorWordWrap)
        let showLineNumbers = !filtering || matches(key: .editorLineNumbers)
        if showTabSize || showInsertSpaces || showWordWrap || showLineNumbers {
            Section("Indentation & Display") {
                if showTabSize {
                    SettingIntStepperRow(
                        key: .editorTabSize,
                        unitSingular: "space",
                        unitPlural: "spaces",
                        range: 1...16,
                        context: editContext,
                        accessibilityID: "PreEditorTabSizeStepper"
                    )
                }
                if showInsertSpaces {
                    SettingToggleRow(
                        key: .editorInsertSpaces,
                        context: editContext,
                        accessibilityID: "PreEditorInsertSpacesToggle"
                    )
                }
                if showWordWrap {
                    SettingToggleRow(
                        key: .editorWordWrap,
                        context: editContext,
                        accessibilityID: "PreEditorWordWrapToggle"
                    )
                }
                if showLineNumbers {
                    SettingToggleRow(
                        key: .editorLineNumbers,
                        context: editContext,
                        accessibilityID: "PreEditorLineNumbersToggle"
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var themePickerRow: some View {
        let key = SettingKey.editorTheme
        if let descriptor = settings.registry.descriptor(forKey: key.rawValue) {
            let current = editContext.stringValue(for: key)
            let resolved = window.settings.resolve(descriptor: descriptor)
            let binding = Binding<String>(
                get: { current },
                set: { editContext.set(.string($0), forKey: key.rawValue) }
            )

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Picker("Theme", selection: binding) {
                        Text("Built-in").tag("")
                        ForEach(syntax.choices.keys.sorted(), id: \.self) { Text($0).tag($0) }
                        if !current.isEmpty && syntax.choices[current] == nil {
                            Text("\(current) (unavailable)").tag(current)
                        }
                    }
                    .disabled(editContext.isReadOnly(descriptor))

                    SettingScopePill(
                        descriptor: descriptor,
                        resolved: resolved,
                        context: editContext,
                        onOpenWorkspace: { state.scope = .workspace }
                    )

                    if editContext.hasExplicitValue(forKey: key.rawValue) && !editContext.isReadOnly(descriptor) {
                        Button("Reset") {
                            editContext.reset(key: key.rawValue)
                        }
                        .controlSize(.small)
                    }
                }
                SettingCaptionRow(descriptor: descriptor, context: editContext)

                if !syntax.problems.isEmpty {
                    ScrollView {
                        Text(syntax.problems.joined(separator: "\n"))
                            .font(.system(.caption, design: .monospaced))
                            .popupSafeTextSelection()
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 64)
                }
            }
            .settingRowHighlight(key: key.rawValue, highlightedKey: state.highlightedKey)
        }
    }

    // MARK: - Environment Category

    @ViewBuilder
    private func environmentSections(filtering: Bool) -> some View {
        let showEnv = !filtering || matches(key: .environmentPathOverride) || matchesKeywords(["shell", "path", "environment"])
        let showTools = !filtering || matchesKeywords(["tools", "command-line", "cli", "git", "gh", "claude", "codex", "agy", "antigravity"])

        if !filtering || matches(key: .terminalHistoryLimit) {
            Section("Terminal History") {
                SettingIntStepperRow(key: .terminalHistoryLimit, unitSingular: "terminal", unitPlural: "terminals",
                                     range: 0...100, context: editContext, accessibilityID: "PreTerminalHistoryLimit")
            }
        }
        if showEnv {
            environmentSection
        }
        if showTools {
            toolsSection
        }
    }

    private var environmentSection: some View {
        let descriptor = settings.registry.descriptor(forKey: SettingKey.environmentPathOverride.rawValue)
        let isGlobalOnlyDisabled = descriptor.map { editContext.isGlobalOnlyInWorkspace($0) } ?? false
        let isDisabled = editContext.isActiveFileMalformed || isGlobalOnlyDisabled

        return Section("Environment") {
            LabeledContent("Shell Environment") {
                HStack(spacing: 10) {
                    if store.isCapturingShell {
                        ProgressView()
                            .controlSize(.small)
                        Text("Capturing login shell…")
                            .foregroundStyle(.paneSecondary)
                    } else {
                        sourceLabel
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Button("Reload") {
                        store.reloadShellEnvironment()
                    }
                    .controlSize(.small)
                    .disabled(store.isCapturingShell)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("PATH Override") {
                    HStack(spacing: 8) {
                        TextField(
                            "PATH Override",
                            text: $store.pathOverride,
                            prompt: Text("/opt/homebrew/bin:~/.local/bin")
                        )
                        .labelsHidden()
                        .font(.system(.body, design: .monospaced))
                        .multilineTextAlignment(.leading)
                        .paneTextField()
                        .frame(maxWidth: 260)
                        .disabled(isDisabled)
                        .onSubmit {
                            store.refreshTools()
                        }
                        .accessibilityIdentifier("PrePathOverrideField")

                        if !store.pathOverride.isEmpty && !isDisabled {
                            Button("Clear") {
                                store.clearPathOverride()
                            }
                            .controlSize(.small)
                        }
                    }
                }

                if let descriptor {
                    SettingCaptionRow(descriptor: descriptor, context: editContext)
                }
            }
            .settingRowHighlight(key: SettingKey.environmentPathOverride.rawValue, highlightedKey: state.highlightedKey)

            LabeledContent("Effective PATH") {
                Text(store.effectivePath.isEmpty ? "—" : store.effectivePath)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.paneSecondary)
                    .popupSafeTextSelection()
                    .lineLimit(3)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 320, alignment: .trailing)
                    .accessibilityIdentifier("PreEffectivePathValue")
            }
        }
    }

    private var toolsSection: some View {
        Section {
            if store.resolvedTools.isEmpty && (store.isCapturingShell || store.isCheckingTools) {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Checking installed tools…")
                        .foregroundStyle(.paneSecondary)
                }
            } else {
                ForEach(store.resolvedTools) { tool in
                    ToolRow(tool: tool)
                }
            }
        } header: {
            HStack {
                Text("Command-Line Tools")
                Spacer()
                if store.isCheckingTools {
                    ProgressView()
                        .controlSize(.small)
                }
                Button("Check Now") {
                    store.refreshTools()
                }
                .controlSize(.small)
                .disabled(store.isCheckingTools || store.isCapturingShell)
            }
        }
    }

    // MARK: - Agents Category

    @ViewBuilder
    private func agentsSections(filtering: Bool) -> some View {
        if !filtering || matches(key: .agentChatProfile) || matchesKeywords(["profile", "chat"]) {
            ChatProfilesSection(context: editContext)
        }
        if !filtering || matches(key: .agentDefaultProvider) {
            Section("Default") {
                SettingEnumPickerRow(key: .agentDefaultProvider, context: editContext)
            }
        }

        let showClaudeBinary = !filtering || matches(key: .agentClaudeBinary)
        let showClaudeModel = !filtering || matches(key: .agentClaudeModel)
        let showClaudePerm = !filtering || matches(key: .agentClaudePermissionMode)
        let showClaudeInteractive = !filtering || matches(key: .agentClaudeInteractiveApprovals)
        let showClaudeEffort = !filtering || matches(key: .agentClaudeEffort)
        let showClaudeIdle = !filtering || matches(key: .agentClaudeIdleTimeoutMinutes)
        if showClaudeBinary || showClaudeModel || showClaudePerm || showClaudeInteractive || showClaudeEffort || showClaudeIdle {
            Section("Claude Code") {
                if showClaudeBinary {
                    SettingTextRow(key: .agentClaudeBinary, context: editContext, monospaced: true)
                }
                if showClaudeModel {
                    SettingTextRow(key: .agentClaudeModel, context: editContext, monospaced: true)
                }
                if showClaudePerm {
                    SettingEnumPickerRow(key: .agentClaudePermissionMode, context: editContext)
                }
                if showClaudeInteractive {
                    SettingToggleRow(key: .agentClaudeInteractiveApprovals, context: editContext)
                }
                if showClaudeEffort {
                    SettingEnumPickerRow(key: .agentClaudeEffort, context: editContext)
                }
                if showClaudeIdle {
                    SettingIntStepperRow(key: .agentClaudeIdleTimeoutMinutes, unitSingular: "minute", unitPlural: "minutes",
                                         range: 0...1440, step: 5, context: editContext, offValue: 0)
                }
            }
        }

        let showCodexBinary = !filtering || matches(key: .agentCodexBinary)
        let showCodexModel = !filtering || matches(key: .agentCodexModel)
        let showCodexEffort = !filtering || matches(key: .agentCodexEffort)
        let showCodexSandbox = !filtering || matches(key: .agentCodexSandbox)
        let showCodexProfile = !filtering || matches(key: .agentCodexProfile)
        let showCodexApproval = !filtering || matches(key: .agentCodexApprovalPolicy)
        let showCodexIdle = !filtering || matches(key: .agentCodexIdleTimeoutMinutes)
        if showCodexBinary || showCodexModel || showCodexEffort || showCodexSandbox || showCodexProfile || showCodexApproval || showCodexIdle {
            Section("Codex") {
                if showCodexBinary {
                    SettingTextRow(key: .agentCodexBinary, context: editContext, monospaced: true)
                }
                if showCodexModel {
                    SettingTextRow(key: .agentCodexModel, context: editContext, monospaced: true)
                }
                if showCodexEffort {
                    SettingEnumPickerRow(key: .agentCodexEffort, context: editContext)
                }
                if showCodexSandbox {
                    SettingEnumPickerRow(key: .agentCodexSandbox, context: editContext)
                }
                if showCodexProfile {
                    SettingTextRow(key: .agentCodexProfile, context: editContext, monospaced: true)
                }
                if showCodexApproval {
                    SettingEnumPickerRow(key: .agentCodexApprovalPolicy, context: editContext)
                }
                if showCodexIdle {
                    SettingIntStepperRow(key: .agentCodexIdleTimeoutMinutes, unitSingular: "minute", unitPlural: "minutes",
                                         range: 0...1440, step: 5, context: editContext, offValue: 0)
                }
            }
        }

        let showAntigravityBinary = !filtering || matches(key: .agentAntigravityBinary)
        let showAntigravityModel = !filtering || matches(key: .agentAntigravityModel)
        let showAntigravityEffort = !filtering || matches(key: .agentAntigravityEffort)
        let showAntigravityIdle = !filtering || matches(key: .agentAntigravityIdleTimeoutMinutes)
        if showAntigravityBinary || showAntigravityModel || showAntigravityEffort || showAntigravityIdle {
            Section("Antigravity") {
                if showAntigravityBinary {
                    SettingTextRow(key: .agentAntigravityBinary, context: editContext, monospaced: true)
                }
                if showAntigravityModel {
                    SettingTextRow(key: .agentAntigravityModel, context: editContext, monospaced: true)
                }
                if showAntigravityEffort {
                    SettingEnumPickerRow(key: .agentAntigravityEffort, context: editContext)
                }
                if showAntigravityIdle {
                    SettingIntStepperRow(key: .agentAntigravityIdleTimeoutMinutes, unitSingular: "minute", unitPlural: "minutes",
                                         range: 0...1440, step: 5, context: editContext, offValue: 0)
                }
            }
        }
    }

    // MARK: - Shared Helpers

    @ViewBuilder
    private var malformedBannerIfNeeded: some View {
        if editContext.isActiveFileMalformed || activeWriteError != nil {
            let scopeTitle = activeScope == .workspace ? "Workspace .pre/settings.json" : "Global settings.json"
            Section {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(activeWriteError ?? "\(scopeTitle) has a syntax error. Editing controls are paused until it is fixed.")
                            .font(.callout)
                        if let firstDiag = activeDiagnostics.first {
                            Text(firstDiag.message)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.paneSecondary)
                                .popupSafeTextSelection()
                        }
                    }
                    Spacer(minLength: 8)
                    Button("Open JSON") {
                        openActiveSettingsJSON()
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    @ViewBuilder
    private var sourceLabel: some View {
        switch store.shellEnvironment?.source {
        case .loginShell(let shell):
            Label("Captured from \(shell)", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.paneSecondary)
                .symbolRenderingMode(.hierarchical)
                .accessibilityIdentifier("PreShellSourceLabel")
        case .fallback(let shell, let reason):
            VStack(alignment: .trailing, spacing: 2) {
                Label("Fallback (\(shell))", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
            }
            .accessibilityIdentifier("PreShellSourceLabel")
        case nil:
            Text("Pending")
                .foregroundStyle(.paneSecondary)
                .accessibilityIdentifier("PreShellSourceLabel")
        }
    }

    private var shortFilePath: String {
        let path = activeFileURL.path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home + "/") {
            return "~" + String(path.dropFirst(home.count))
        }
        return path
    }

    private func openActiveSettingsJSON() {
        if activeScope == .workspace {
            settings.openWorkspaceSettings(in: window)
        } else {
            settings.openGlobalSettings(in: window)
        }
    }


    // MARK: - Search Matching

    private func matches<T>(key: SettingKey<T>) -> Bool {
        guard let descriptor = settings.registry.descriptor(forKey: key.rawValue) else { return false }
        return matchesDescriptor(descriptor)
    }

    private func matchesDescriptor(_ descriptor: SettingDescriptor) -> Bool {
        let q = trimmedQuery.lowercased()
        guard !q.isEmpty else { return true }
        if descriptor.title.lowercased().contains(q)
            || descriptor.key.lowercased().contains(q)
            || descriptor.description.lowercased().contains(q)
            || descriptor.section.title.lowercased().contains(q) {
            return true
        }
        return descriptor.aliases.contains { $0.lowercased().contains(q) }
    }

    private func matchesKeywords(_ keywords: [String]) -> Bool {
        let q = trimmedQuery.lowercased()
        guard !q.isEmpty else { return true }
        return keywords.contains { $0.contains(q) || q.contains($0) }
    }

    private func matchCount(in category: SettingsCategory) -> Int {
        var count = settings.registry.descriptors.filter {
            SettingsCategory.category(for: $0.section) == category && matchesDescriptor($0)
        }.count
        if category == .keyboard {
            let registry = CommandRegistry(overrides: settings.globalLayer.values["commands.keybindings"])
            count += EditorCommand.allCases.filter { KeyboardShortcutsSections.matches($0, query: trimmedQuery, registry: registry) }.count
        }
        if category == .environment {
            if matchesKeywords(["shell", "environment"]) && !matches(key: .environmentPathOverride) {
                count += 1
            }
            if matchesKeywords(["tools", "command-line", "cli", "git", "gh", "claude", "codex", "agy", "antigravity"]) {
                count += 1
            }
        }
        return count
    }
}

// MARK: - Row Highlighting (Hook for Step 16 AFM3 Proposals)

private extension View {
    func settingRowHighlight(key: String, highlightedKey: String?) -> some View {
        let isHighlighted = highlightedKey == key
        return self
            .id(key)
            .padding(.vertical, isHighlighted ? 4 : 0)
            .padding(.horizontal, isHighlighted ? 6 : 0)
            .background {
                if isHighlighted {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.accentColor.opacity(0.12))
                }
            }
            .overlay {
                if isHighlighted {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 1)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: isHighlighted)
    }
}

// MARK: - Schema-Driven Controls

private struct SettingScopePill: View {
    let descriptor: SettingDescriptor
    let resolved: ResolvedSetting?
    let context: SettingsEditContext
    var onOpenWorkspace: (() -> Void)? = nil

    var body: some View {
        if context.scope == .global,
           let resolved,
           resolved.isOverriddenInWorkspace,
           let wsValue = resolved.workspaceValue {
            if let onOpenWorkspace {
                Button {
                    onOpenWorkspace()
                } label: {
                    Text("Workspace: \(resolved.descriptor.format(wsValue))")
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Overridden in this workspace's .pre/settings.json. Click to edit in Workspace scope.")
            } else {
                Text("Workspace: \(resolved.descriptor.format(wsValue))")
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
                    .help("Overridden by this workspace's .pre/settings.json")
            }
        } else if context.scope == .workspace,
                  context.hasExplicitValue(forKey: descriptor.key),
                  descriptor.scope != .global {
            Text("Overridden")
                .font(.caption2)
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.accentColor.opacity(0.12), in: Capsule())
                .help("Set in this workspace's .pre/settings.json")
        }
    }
}

private struct SettingCaptionRow: View {
    let descriptor: SettingDescriptor
    let context: SettingsEditContext

    var body: some View {
        HStack(spacing: 6) {
            Text(descriptor.description)
                .font(.caption)
                .foregroundStyle(.paneSecondary)
            if descriptor.scope == .global {
                Text("Global only")
                    .font(.caption2)
                    .foregroundStyle(.paneTertiary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
                if context.scope == .workspace {
                    Button("Edit in Global") {
                        context.switchToGlobal()
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }
        }
    }
}

private struct SettingToggleRow: View {
    let key: SettingKey<Bool>
    let context: SettingsEditContext
    var accessibilityID: String? = nil

    var body: some View {
        if let descriptor = context.settings.registry.descriptor(forKey: key.rawValue) {
            let resolved = context.effective.resolve(descriptor: descriptor)
            let current = context.boolValue(for: key)
            let isReadOnly = context.isReadOnly(descriptor)
            let binding = Binding<Bool>(
                get: { current },
                set: { context.set(.bool($0), forKey: key.rawValue) }
            )

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    toggleView(title: descriptor.title, binding: binding)
                        .disabled(isReadOnly)
                    SettingScopePill(
                        descriptor: descriptor,
                        resolved: resolved,
                        context: context,
                        onOpenWorkspace: { context.window.settingsViewState.scope = .workspace }
                    )
                    if context.scope == .workspace && context.hasExplicitValue(forKey: key.rawValue) && !isReadOnly {
                        Button("Reset") {
                            context.reset(key: key.rawValue)
                        }
                        .controlSize(.small)
                    }
                }
                SettingCaptionRow(descriptor: descriptor, context: context)
            }
            .settingRowHighlight(key: key.rawValue, highlightedKey: context.highlightedKey)
        }
    }

    @ViewBuilder
    private func toggleView(title: String, binding: Binding<Bool>) -> some View {
        if let accessibilityID {
            Toggle(title, isOn: binding).accessibilityIdentifier(accessibilityID)
        } else {
            Toggle(title, isOn: binding)
        }
    }
}

private struct SettingIntStepperRow: View {
    let key: SettingKey<Int>
    let unitSingular: String
    let unitPlural: String
    let range: ClosedRange<Int>
    var step: Int = 1
    let context: SettingsEditContext
    var accessibilityID: String? = nil
    var unlimitedValue: Int? = nil
    var offValue: Int? = nil

    var body: some View {
        if let descriptor = context.settings.registry.descriptor(forKey: key.rawValue) {
            let resolved = context.effective.resolve(descriptor: descriptor)
            let current = context.intValue(for: key)
            let isReadOnly = context.isReadOnly(descriptor)
            let binding = Binding<Int>(
                get: { current },
                set: { context.set(.int($0), forKey: key.rawValue) }
            )

            VStack(alignment: .leading, spacing: 4) {
                LabeledContent(descriptor.title) {
                    HStack(spacing: 8) {
                        stepperView(value: current, binding: binding)
                            .disabled(isReadOnly)
                        SettingScopePill(
                            descriptor: descriptor,
                            resolved: resolved,
                            context: context,
                            onOpenWorkspace: { context.window.settingsViewState.scope = .workspace }
                        )
                        if context.hasExplicitValue(forKey: key.rawValue) && !isReadOnly {
                            Button("Reset") {
                                context.reset(key: key.rawValue)
                            }
                            .controlSize(.small)
                        }
                    }
                }
                SettingCaptionRow(descriptor: descriptor, context: context)
            }
            .settingRowHighlight(key: key.rawValue, highlightedKey: context.highlightedKey)
        }
    }

    @ViewBuilder
    private func stepperView(value: Int, binding: Binding<Int>) -> some View {
        let label: String = if value == unlimitedValue {
            "Unlimited"
        } else if value == offValue {
            "Off"
        } else {
            "\(value) \(value == 1 ? unitSingular : unitPlural)"
        }
        if let accessibilityID {
            Stepper(label, value: binding, in: range, step: step).accessibilityIdentifier(accessibilityID)
        } else {
            Stepper(label, value: binding, in: range, step: step)
        }
    }
}

private struct SettingDoubleStepperRow: View {
    let key: SettingKey<Double>
    let unit: String
    let range: ClosedRange<Double>
    let step: Double
    let context: SettingsEditContext
    var accessibilityID: String? = nil

    var body: some View {
        if let descriptor = context.settings.registry.descriptor(forKey: key.rawValue) {
            let resolved = context.effective.resolve(descriptor: descriptor)
            let current = context.doubleValue(for: key)
            let isReadOnly = context.isReadOnly(descriptor)
            let binding = Binding<Double>(
                get: { current },
                set: { context.set(.double($0), forKey: key.rawValue) }
            )

            VStack(alignment: .leading, spacing: 4) {
                LabeledContent(descriptor.title) {
                    HStack(spacing: 8) {
                        stepperView(value: current, binding: binding)
                            .disabled(isReadOnly)
                        SettingScopePill(
                            descriptor: descriptor,
                            resolved: resolved,
                            context: context,
                            onOpenWorkspace: { context.window.settingsViewState.scope = .workspace }
                        )
                        if context.hasExplicitValue(forKey: key.rawValue) && !isReadOnly {
                            Button("Reset") {
                                context.reset(key: key.rawValue)
                            }
                            .controlSize(.small)
                        }
                    }
                }
                SettingCaptionRow(descriptor: descriptor, context: context)
            }
            .settingRowHighlight(key: key.rawValue, highlightedKey: context.highlightedKey)
        }
    }

    @ViewBuilder
    private func stepperView(value: Double, binding: Binding<Double>) -> some View {
        let formatted = value.rounded(.towardZero) == value
            ? "\(Int(value)) \(unit)"
            : String(format: "%.1f %@", value, unit)
        if let accessibilityID {
            Stepper(formatted, value: binding, in: range, step: step).accessibilityIdentifier(accessibilityID)
        } else {
            Stepper(formatted, value: binding, in: range, step: step)
        }
    }
}

private struct SettingEnumPickerRow: View {
    let key: SettingKey<String>
    let context: SettingsEditContext

    var body: some View {
        if let descriptor = context.settings.registry.descriptor(forKey: key.rawValue),
           case .enumeration(let options) = descriptor.valueType {
            let resolved = context.effective.resolve(descriptor: descriptor)
            let current = context.stringValue(for: key)
            let isReadOnly = context.isReadOnly(descriptor)
            let binding = Binding<String>(
                get: { current },
                set: { context.set(.string($0), forKey: key.rawValue) }
            )

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Picker(descriptor.title, selection: binding) {
                        ForEach(options, id: \.value) { option in
                            Text(option.label).tag(option.value)
                        }
                    }
                    .disabled(isReadOnly)
                    SettingScopePill(
                        descriptor: descriptor,
                        resolved: resolved,
                        context: context,
                        onOpenWorkspace: { context.window.settingsViewState.scope = .workspace }
                    )
                    if context.hasExplicitValue(forKey: key.rawValue) && !isReadOnly {
                        Button("Reset") {
                            context.reset(key: key.rawValue)
                        }
                        .controlSize(.small)
                    }
                }
                SettingCaptionRow(descriptor: descriptor, context: context)
            }
            .settingRowHighlight(key: key.rawValue, highlightedKey: context.highlightedKey)
        }
    }
}

// MARK: - Chat Profiles

/// Settings › Agents › Chat Modes: the built-in modes (Ask, Plan, Code) plus any saved
/// overrides or skill entries in `agent.chatProfiles`. Edit opens a form that writes only on Save.
private struct ChatProfilesSection: View {
    let context: SettingsEditContext
    @StateObject private var editing = ChatProfileEditing()

    private var layerValue: SettingValue? {
        switch context.scope {
        case .global: context.settings.globalLayer.values["agent.chatProfiles"]
        case .workspace: context.window.workspaceSettingsLayer?.values["agent.chatProfiles"]
        }
    }

    /// Mode overrides written in the active settings file.
    private var custom: [ChatProfile] {
        let all = ChatProfiles(setting: layerValue ?? .array([]))
        let names = Set(customNames)
        return all.profiles.filter { names.contains($0.name.lowercased()) }
    }

    /// Instruction-only entries in the active settings file (loaded as skills).
    private var extractedSkills: [AgentSkill] {
        ChatProfiles(setting: layerValue ?? .array([])).extractedSkills
    }

    private var customNames: [String] {
        guard case .array(let items)? = layerValue else { return [] }
        return items.compactMap { $0.objectValue?["name"]?.stringValue?.trimmingCharacters(in: .whitespaces).lowercased() }
    }

    private func write(_ profiles: [ChatProfile], keeping skills: [AgentSkill]) {
        let skillEntries = skills.map {
            ChatProfile(name: $0.name, autonomy: .readOnly, instructions: $0.body, summary: $0.description)
        }
        let combined = profiles + skillEntries
        if combined.isEmpty { context.reset(key: "agent.chatProfiles") } else {
            context.set(ChatProfiles.settingValue(combined), forKey: "agent.chatProfiles")
        }
    }

    var body: some View {
        let custom = custom
        let skills = extractedSkills
        let customNames = Set(custom.map { $0.name.lowercased() })
        let isBusy = context.isActiveFileMalformed || editing.target != nil
        Section {
            SettingTextRow(key: .agentChatProfile, context: context)
            ForEach(ChatProfile.builtIn.filter { !customNames.contains($0.name.lowercased()) }) { profile in
                if editing.target == .new(profile.name.lowercased()) {
                    editor(for: profile, isNew: true) { write(custom + [$0], keeping: skills) }
                } else {
                    LabeledContent {
                        Button("Customize") { editing.target = .new(profile.name.lowercased()) }
                            .controlSize(.small)
                            .disabled(isBusy)
                    } label: {
                        Text(profile.name)
                        Text(ChatProfileEditor.detail(profile))
                    }
                }
            }
            ForEach(Array(custom.enumerated()), id: \.element.name) { index, profile in
                if editing.target == .existing(profile.name.lowercased()) {
                    editor(for: profile, isNew: false) { edited in
                        var list = custom
                        list[index] = edited
                        write(list, keeping: skills)
                    }
                } else {
                    LabeledContent {
                        HStack(spacing: 6) {
                            Button("Edit") { editing.target = .existing(profile.name.lowercased()) }
                                .controlSize(.small)
                            Button(role: .destructive) {
                                var list = custom
                                list.remove(at: index)
                                write(list, keeping: skills)
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .help(profile.isBuiltInMode ? "Reset Mode to Default" : "Remove Mode")
                            .accessibilityLabel("Remove \(profile.name)")
                        }
                        .disabled(isBusy)
                    } label: {
                        Text(profile.name)
                        Text(ChatProfileEditor.detail(profile))
                    }
                }
            }
            ForEach(Array(skills.enumerated()), id: \.element.id) { index, skill in
                LabeledContent {
                    Button(role: .destructive) {
                        var remaining = skills
                        remaining.remove(at: index)
                        write(custom, keeping: remaining)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Remove Skill Entry")
                    .accessibilityLabel("Remove \(skill.name)")
                    .disabled(isBusy)
                } label: {
                    Text(skill.name)
                    Text(skill.description.isEmpty ? "Loaded as a skill (from agent.chatProfiles)" : "Skill · \(skill.description)")
                }
            }
        } header: {
            Text("Chat Modes")
        } footer: {
            Text("Pick a mode (Ask, Plan or Code) next to a chat's Send button. Modes map to each provider's permission level and can pin skills by name. Reusable skills live in .pre/skills/<name>/SKILL.md, .agents/skills/<name>/SKILL.md or ~/Library/Application Support/Pre/skills/; Pre bundles the plan skill.")
                .font(.caption)
                .foregroundStyle(.paneSecondary)
        }
    }

    private func editor(for profile: ChatProfile, isNew: Bool, save: @escaping @MainActor (ChatProfile) -> Void) -> some View {
        ChatProfileEditor(profile: profile, isNew: isNew, isReadOnly: context.isActiveFileMalformed,
                          onSave: { save($0); editing.target = nil },
                          onCancel: { editing.target = nil })
    }
}

/// Which profile's form is open. At most one at a time.
@MainActor
private final class ChatProfileEditing: ObservableObject {
    enum Target: Equatable {
        case existing(String)     // lowercased custom profile name
        case new(String)          // lowercased built-in name being customized
        case added(ChatProfile)   // a new profile from Add Profile
    }
    @Published var target: Target?
}

@MainActor
private final class ChatProfileDraft: ObservableObject {
    @Published var profile: ChatProfile
    init(_ profile: ChatProfile) { self.profile = profile }
}

private struct ChatProfileEditor: View {
    let profile: ChatProfile
    /// A customized built-in or an added profile, not yet in the settings file.
    let isNew: Bool
    let isReadOnly: Bool
    let onSave: @MainActor (ChatProfile) -> Void
    let onCancel: @MainActor () -> Void
    @StateObject private var store: ChatProfileDraft
    private var draft: ChatProfile {
        get { store.profile }
        nonmutating set { store.profile = newValue }
    }

    init(profile: ChatProfile, isNew: Bool, isReadOnly: Bool,
         onSave: @escaping @MainActor (ChatProfile) -> Void, onCancel: @escaping @MainActor () -> Void) {
        self.profile = profile
        self.isNew = isNew
        self.isReadOnly = isReadOnly
        self.onSave = onSave
        self.onCancel = onCancel
        _store = StateObject(wrappedValue: ChatProfileDraft(profile))
    }

    /// The row's second line: autonomy, suggested provider, pinned skills and summary.
    static func detail(_ profile: ChatProfile) -> String {
        let skills = profile.skills.isEmpty ? nil : "Skills: " + profile.skills.joined(separator: ", ")
        return ([profile.autonomy.displayName, profile.provider?.displayName, skills]
            + [profile.summary.isEmpty ? nil : profile.summary])
            .compactMap { $0 }.joined(separator: " · ")
    }

    private var hasName: Bool { !draft.name.trimmingCharacters(in: .whitespaces).isEmpty }

    private func save() {
        guard hasName else { return }
        guard isNew || draft != profile else { onCancel(); return }
        var edited = draft
        edited.name = edited.name.trimmingCharacters(in: .whitespaces)
        onSave(edited)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField("Name", text: $store.profile.name)
                    .paneTextField()
                    .frame(maxWidth: 160)
                    .onSubmit(save)
                    .accessibilityLabel("Profile name")
                Picker("Autonomy", selection: $store.profile.autonomy) {
                    ForEach(ChatAutonomy.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("Autonomy")
                Picker("Suggested provider", selection: $store.profile.provider) {
                    Text("Any provider").tag(ChatProvider?.none)
                    ForEach(ChatProvider.allCases, id: \.self) { Text($0.displayName).tag(Optional($0)) }
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("Suggested provider")
                Spacer()
            }
            TextField("What it's for", text: $store.profile.summary)
                .paneTextField()
            if draft.provider == nil || draft.provider?.agentProvider != nil {
                HStack(spacing: 8) {
                    TextField("Default model (e.g. opus, fable)", text: Binding(
                        get: { draft.model ?? "" },
                        set: { draft.model = $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }))
                        .paneTextField()
                        .accessibilityLabel("Default model")
                    let effortLevels: [String] = {
                        var levels = AgentModelOption.effortLevels(for: draft.provider)
                        if let current = draft.effort, !current.isEmpty, !levels.contains(current) {
                            levels.append(current)
                        }
                        return levels
                    }()
                    Picker("Effort", selection: Binding(
                        get: { draft.effort ?? "" },
                        set: { draft.effort = $0.isEmpty ? nil : $0 })) {
                        Text("Default effort").tag("")
                        ForEach(effortLevels, id: \.self) {
                            Text(AgentModelOption.effortLabel($0)).tag($0)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityLabel("Default thinking effort")
                }
            }
            TextField("Pinned skills (comma-separated, e.g. plan)", text: Binding(
                get: { draft.skills.joined(separator: ", ") },
                set: { raw in
                    draft.skills = raw.split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                }))
                .paneTextField()
                .accessibilityLabel("Pinned skills")
            TextField("Extra instructions added to messages", text: $store.profile.instructions, axis: .vertical)
                .lineLimit(2...8)
                .paneTextField()
            }
            .disabled(isReadOnly)
            HStack(spacing: 8) {
                if !hasName {
                    Text("Give the profile a name to save it")
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                }
                Spacer()
                Button("Cancel") { onCancel() }
                Button("Save", action: save)
                    .buttonStyle(.borderedProminent)
                    .disabled(!hasName || isReadOnly)
            }
        }
    }
}

@MainActor
private final class SettingTextDraft: ObservableObject {
    @Published var text: String
    private var commitTask: Task<Void, Never>?

    init(initial: String) {
        self.text = initial
    }

    func cancelPending() {
        commitTask?.cancel()
        commitTask = nil
    }

    func syncExternal(_ external: String) {
        cancelPending()
        if text != external {
            text = external
        }
    }

    func scheduleCommit(_ action: @escaping @MainActor (String) -> Void) {
        let current = text
        commitTask?.cancel()
        commitTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            action(current)
        }
    }

    func commitNow(_ action: @escaping @MainActor (String) -> Void) {
        cancelPending()
        action(text)
    }
}

private struct SettingTextRow: View {
    let key: SettingKey<String>
    let context: SettingsEditContext
    var monospaced: Bool = false
    var accessibilityID: String? = nil

    var body: some View {
        SettingTextRowInner(
            key: key,
            context: context,
            monospaced: monospaced,
            accessibilityID: accessibilityID
        )
        .id("\(key.rawValue).\(context.scope.rawValue)")
    }
}

private struct SettingTextRowInner: View {
    let key: SettingKey<String>
    let context: SettingsEditContext
    let monospaced: Bool
    let accessibilityID: String?

    @StateObject private var draft: SettingTextDraft

    init(
        key: SettingKey<String>,
        context: SettingsEditContext,
        monospaced: Bool,
        accessibilityID: String?
    ) {
        self.key = key
        self.context = context
        self.monospaced = monospaced
        self.accessibilityID = accessibilityID
        self._draft = StateObject(wrappedValue: SettingTextDraft(
            initial: context.stringValue(for: key)
        ))
    }

    var body: some View {
        if let descriptor = context.settings.registry.descriptor(forKey: key.rawValue) {
            let resolved = context.effective.resolve(descriptor: descriptor)
            let current = context.stringValue(for: key)
            let isReadOnly = context.isReadOnly(descriptor)

            VStack(alignment: .leading, spacing: 4) {
                LabeledContent(descriptor.title) {
                    HStack(spacing: 8) {
                        fieldView(descriptor: descriptor)
                            .labelsHidden()
                            .multilineTextAlignment(.leading)
                            .paneTextField()
                            .frame(maxWidth: 240)
                            .disabled(isReadOnly)
                            .onChange(of: draft.text) {
                                guard !isReadOnly, draft.text != current else { return }
                                draft.scheduleCommit { value in
                                    context.set(.string(value), forKey: key.rawValue)
                                }
                            }
                            .onSubmit {
                                guard !isReadOnly else { return }
                                draft.commitNow { value in
                                    context.set(.string(value), forKey: key.rawValue)
                                }
                            }
                            .onChange(of: current) {
                                draft.syncExternal(current)
                            }
                            .onDisappear {
                                draft.cancelPending()
                            }

                        SettingScopePill(
                            descriptor: descriptor,
                            resolved: resolved,
                            context: context,
                            onOpenWorkspace: { context.window.settingsViewState.scope = .workspace }
                        )

                        if context.hasExplicitValue(forKey: key.rawValue) && !isReadOnly {
                            Button(context.scope == .workspace ? "Reset" : "Clear") {
                                draft.cancelPending()
                                context.reset(key: key.rawValue)
                            }
                            .controlSize(.small)
                        }
                    }
                }
                SettingCaptionRow(descriptor: descriptor, context: context)
            }
            .settingRowHighlight(key: key.rawValue, highlightedKey: context.highlightedKey)
        }
    }

    @ViewBuilder
    private func fieldView(descriptor: SettingDescriptor) -> some View {
        let base = TextField(
            descriptor.title,
            text: $draft.text,
            prompt: Text(descriptor.placeholder ?? "")
        )
        .font(monospaced ? .system(.body, design: .monospaced) : .body)

        if let accessibilityID {
            base.accessibilityIdentifier(accessibilityID)
        } else {
            base
        }
    }
}

private struct ToolRow: View {
    let tool: ResolvedTool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            statusIcon
                .frame(width: 16)
                .accessibilityHidden(true)

            Text(tool.name)
                .font(.system(.body, design: .monospaced).weight(.medium))
                .frame(width: 64, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                Text(primaryText)
                    .foregroundStyle(tool.isAvailable ? .primary : .secondary)
                    .popupSafeTextSelection()
                if let path = tool.executablePath {
                    Text(path)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.paneSecondary)
                        .popupSafeTextSelection()
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(tool.name): \(accessibilitySummary)")
        .accessibilityIdentifier("PreToolRow_\(tool.name)")
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch tool.status {
        case .found:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .versionUnavailable:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        case .notFound:
            Image(systemName: "minus.circle")
                .foregroundStyle(.paneSecondary)
        }
    }

    private var primaryText: String {
        switch tool.status {
        case .found(_, let version):
            return version
        case .versionUnavailable(_, let detail):
            return detail
        case .notFound:
            return "Not found"
        }
    }

    private var accessibilitySummary: String {
        switch tool.status {
        case .found(let path, let version):
            return "\(version) at \(path)"
        case .versionUnavailable(let path, let detail):
            return "\(detail) at \(path)"
        case .notFound:
            return "Not found"
        }
    }
}
