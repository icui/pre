#if os(iOS)
import EditorCore
import GameController
import PreFiles
import PreWorkspaceUI
import SwiftUI

@MainActor
final class CommandPaletteState: ObservableObject {
    @Published var isOpen = false
    private var isOnScreen = false
    private var reopens = false

    /// iPadOS keeps a popover for over a second after it looks closed and ignores requests to show it again
    /// until then, so opening it in that time waits for the old one to go.
    func open() {
        if isClosing { reopens = true } else { isOpen = true }
    }

    func appeared() { isOnScreen = true }

    var canFocus: Bool { isOnScreen && isOpen && !isClosing }

    func disappeared() {
        isOnScreen = false
        guard reopens else { return }
        reopens = false
        // After the popover has reported its own closing, which sets `isOpen` to false.
        Task { isOpen = true }
    }

    /// After a tap outside, `isOpen` stays true until the popover has gone.
    private var isClosing: Bool {
        guard isOnScreen else { return false }
        return !isOpen || UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController?.presentedViewController }
            .contains { $0.isBeingDismissed }
    }
}

/// Toolbar button showing the project title; tapping it or pressing ⌘L opens the command palette. A plain
/// button in the bar's own glass, because iPadOS turns only those into the popover they open, as with a menu.
/// The bar's centered item gets neither.
struct WorkspaceCommandBar: View {
    @EnvironmentObject private var model: IPadModel
    @ObservedObject var palette: CommandPaletteState

    var body: some View {
        Button {
            palette.open()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(model.projectTitle)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(width: WorkspaceToolbarFit(model).commandBarWidth)
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
        }
        // Opens on touch-down, as a system menu does. The button's own action still serves VoiceOver.
        .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in
            if !palette.isOpen { palette.open() }
        })
        .accessibilityLabel("Command Bar, \(model.projectTitle)")
        .accessibilityHint("Opens search for files and commands.")
        .popover(isPresented: $palette.isOpen, arrowEdge: .top) {
            CommandPalette()
                .presentationCompactAdaptation(.popover)
        }
    }
}

/// Searches entries, projects, files, commands and tasks. The field has focus from the start, so ↑, ↓,
/// Return and Esc work while typing.
struct CommandPalette: View {
    @EnvironmentObject private var model: IPadModel
    @FocusState private var focused: Bool
    /// `-PreiPadPaletteQuery` fills it in for simulator checks (see docs/TEMPORARY.md).
    @State private var query = UserDefaults.standard.string(forKey: "PreiPadPaletteQuery") ?? ""
    /// The row picked with ↑ and ↓; nil is the first, so files found later keep a picked row selected.
    @State private var selectedID: String?
    /// Everything in the project, read each time the palette opens; nil until then.
    @State private var files: [QuickOpenFile]?
    @State private var lookup = QuickOpenFile.Lookup()
    /// Runs once the palette has closed.
    @State private var pending: (result: Result, alternate: Bool)?
    private static let rowHeight: CGFloat = 44

    private enum Result: Identifiable {
        case entry(SmartEntry)
        case command(EditorCommand)
        case task(TaskDefinition)
        case project(Project)

        var id: String {
            switch self {
            case .entry(let entry): entry.id
            case .command(let command): "command:" + command.rawValue
            case .task(let task): "run-task:" + task.label
            case .project(let project): "project:" + project.id.value.uuidString
            }
        }

        var title: String {
            switch self {
            case .entry(let entry): entry.title
            case .command(let command): command.descriptor.title
            case .task(let task): task.label
            case .project(let project): project.name
            }
        }
    }

    private struct LookupRequest: Equatable {
        let query: String
        let isIndexed: Bool
    }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespaces) }

    private var results: [Result] {
        let text = trimmedQuery
        let exact = lookup.query == text ? lookup.exact : nil
        // As on the Mac, a leading slash limits matches to commands, unless it starts an existing path.
        let commandsOnly = text.hasPrefix("/") && exact == nil
        let query = commandsOnly ? text.dropFirst().trimmingCharacters(in: .whitespaces) : text

        let entries = model.sidebarList(limitVisibleRows: false).visibleEntries
        let hasUnread = entries.contains(where: \.isUnread)
        let listed = Set(entries.map(\.id))
        var ranked: [(score: Int, title: String, result: Result)] = []
        if !commandsOnly {
            // While a longer query is looked up, the last matches that still fit stay.
            var found: [SmartEntry.ID: (score: Int, title: String, entry: SmartEntry)] = [:]
            for (score, file) in QuickOpenFile.scored(query, files: lookup.files, exact: exact) {
                let entry = model.entry(for: file.url, isDirectory: file.isFolder)
                found[entry.id] = (score, file.path, entry)
            }
            for entry in entries {
                // A recent file also matches by its path.
                let scores = [CommandRegistry.score(query, in: entry.title).map { $0 + 4 }, found[entry.id]?.score]
                if let best = scores.compactMap({ $0 }).max() { ranked.append((best, entry.title, .entry(entry))) }
            }
            for match in found.values where !listed.contains(match.entry.id) {
                ranked.append((match.score, match.title, .entry(match.entry)))
            }
            for project in model.library.projects where project.id != model.selectedProject || model.workspace == nil {
                if let score = CommandRegistry.score(query, in: project.name) {
                    ranked.append((score, project.name, .project(project)))
                }
            }
        }
        for command in IPadModel.menuCommands {
            // Checking nextUnreadEntry would rank the same sidebar again.
            guard command == .nextUnread ? hasUnread : model.available(command) else { continue }
            if !commandsOnly {
                switch command {
                case .home where listed.contains(SmartEntry.homeID),
                     .settings where listed.contains(SmartEntry.settingsID),
                     .userGuide where listed.contains(SmartEntry.userGuide.id),
                     .showHistory where listed.contains(SmartEntry.historyID): continue
                default: break
                }
            }
            let title = command.descriptor.title
            if let score = CommandRegistry.score(query, in: title) { ranked.append((score, title, .command(command))) }
        }
        // Running a task by its label, as ⌘L does on the Mac.
        let explicitlyRunningTask = query.lowercased().hasPrefix("run task")
        for task in model.tasksCatalog.workspaceAndDetected {
            let prefixed = explicitlyRunningTask ? CommandRegistry.score(query, in: "Run Task " + task.label) : nil
            let scores = [CommandRegistry.score(query, in: task.label), prefixed]
            if let best = scores.compactMap({ $0 }).max() {
                ranked.append((best + (query.isEmpty ? 0 : 5), task.label, .task(task)))
            }
        }
        // Without a query, the order above: the sidebar's, then projects, commands and tasks.
        guard !query.isEmpty else { return ranked.map(\.result) }
        return ranked.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.title != $1.title { return $0.title < $1.title }
            return $0.result.id < $1.result.id
        }.map(\.result)
    }

    var body: some View {
        let matches = results
        let selection = matches.firstIndex { $0.id == selectedID } ?? 0
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.body.weight(.medium))
                    .foregroundStyle(.paneSecondary)
                TextField("Search files and commands", text: $query)
                    .focused($focused)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.go)
                    .onChange(of: query) { selectedID = nil }
                    .onKeyPress(.downArrow) {
                        if matches.indices.contains(selection + 1) { selectedID = matches[selection + 1].id }
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        if matches.indices.contains(selection - 1) { selectedID = matches[selection - 1].id }
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        dismiss()
                        return .handled
                    }
                    .onKeyPress(keys: [.return]) { press in
                        guard press.modifiers.contains(.option), matches.indices.contains(selection) else { return .ignored }
                        choose(matches[selection], alternate: true)
                        return .handled
                    }
                    .onSubmit {
                        if matches.indices.contains(selection) { choose(matches[selection], alternate: Self.isOptionDown) }
                    }
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.paneTertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.paneSecondary)
                        .frame(width: 24, height: 24)
                        .background(Color.secondary.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close")
            }
            .padding(.horizontal, 14)
            .frame(height: 48)

            Divider()

            if matches.isEmpty, files == nil, model.workspace != nil {
                ProgressView("Searching Project…")
                    .frame(height: 180)
            } else if matches.isEmpty {
                ContentUnavailableView.search(text: query)
                    .frame(height: 180)
            } else {
                ScrollViewReader { proxy in
                    // The field drives selection. Buttons activate even the already selected row.
                    List(selection: .constant(Optional(selection))) {
                        ForEach(Array(matches.enumerated()), id: \.element.id) { index, match in
                            Button {
                                choose(match, alternate: Self.isOptionDown)
                            } label: {
                                row(for: match)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(.rect)
                            }
                            .compactContextMenu(highlight: .rounded) {
                                if let opensPopup = alternateIsPopup(for: match) {
                                    ContextMenuItem.button(opensPopup ? "Open as Popup" : "Open in Pane",
                                                           systemImage: opensPopup ? "rectangle.on.rectangle" : "rectangle.inset.filled") {
                                        choose(match, alternate: true)
                                    }
                                }
                            }
                            .foregroundStyle(.primary)
                            .tag(index)
                            .listRowInsets(EdgeInsets(top: 0, leading: 18, bottom: 0, trailing: 18))
                            .listRowSeparator(.hidden)
                            .id(match.id)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .environment(\.defaultMinListRowHeight, Self.rowHeight)
                    .contentMargins(.vertical, 8, for: .scrollContent)
                    .frame(idealHeight: min(CGFloat(matches.count) * Self.rowHeight + 16, 376), maxHeight: 376)
                    .onChange(of: selection) {
                        if matches.indices.contains(selection) {
                            proxy.scrollTo(matches[selection].id, anchor: .center)
                        }
                    }
                }
            }
        }
        .frame(minWidth: 280, idealWidth: 540, maxWidth: 540)
        .onDisappear {
            runPending()
            model.commandPalette.disappeared()
        }
        .onAppear {
            model.commandPalette.appeared()
            // Bringing up the on-screen keyboard makes the opening animation hitch, so it follows. With a
            // hardware keyboard the field takes keys at once.
            if GCKeyboard.coalesced != nil { focused = true }
        }
        .task {
            guard let workspace = model.workspace else { return }
            let found = await QuickOpenFile.collect(in: workspace)
            if !Task.isCancelled { files = found }
        }
        .task(id: LookupRequest(query: trimmedQuery, isIndexed: files != nil)) {
            guard let workspace = model.workspace else { return }
            if let found = await QuickOpenFile.lookup(trimmedQuery, files: files ?? [], in: workspace) { lookup = found }
        }
        .task {
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            // An outside tap starts dismissal before SwiftUI cancels this view's task.
            guard model.commandPalette.canFocus, !focused else { return }
            focused = true
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Command Palette")
    }

    @ViewBuilder
    private func row(for match: Result) -> some View {
        switch match {
        case .entry(let entry):
            let entry = model.decorated(entry)
            SmartEntryLabel(entry: entry, selected: false, emphasized: false) {
                SmartEntryIcon(entry: entry, isInPane: false, emphasized: false)
            } trailing: {
                // The folder tells files with the same name apart.
                if [.file, .folder].contains(entry.kind), let folder = entry.detail {
                    Text(folder)
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                SmartEntryBadgeSlot(badge: entry.badge, emphasized: false)
            }
        case .task(let task):
            HStack(spacing: 8) {
                Image(systemName: "play")
                    .font(.system(size: 13))
                    .foregroundStyle(.paneSecondary)
                    .frame(width: 20, alignment: .center)
                Text(task.label)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text("Run Task · \(task.source.displayName)")
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
            }
        case .command(let command):
            HStack(spacing: 8) {
                Image(systemName: "command")
                    .font(.system(size: 13))
                    .foregroundStyle(.paneSecondary)
                    .frame(width: 20, alignment: .center)
                Text(command.descriptor.title)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(command.descriptor.category)
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
            }
        case .project(let project):
            HStack(spacing: 8) {
                Image(systemName: project.isAppManaged ? "folder" : "folder.badge.person.crop")
                    .font(.system(size: 13))
                    .foregroundStyle(.paneSecondary)
                    .frame(width: 20, alignment: .center)
                Text(project.name)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text("Project")
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
            }
        }
    }

    /// ⌥ held for a click or Return, which swaps a popup for a pane and the reverse.
    private static var isOptionDown: Bool {
        guard let keys = GCKeyboard.coalesced?.keyboardInput else { return false }
        return [GCKeyCode.leftAlt, .rightAlt].contains { keys.button(forKeyCode: $0)?.isPressed == true }
    }

    /// Whether the other placement is a popup rather than a pane, or nil if the result has only one.
    private func alternateIsPopup(for result: Result) -> Bool? {
        switch result {
        case .entry(let entry): return !model.opensAsPopup(entry)
        case .command(let command): return model.opensAsPopup(command).map { !$0 }
        case .task, .project: return nil
        }
    }

    private func choose(_ result: Result, alternate: Bool = false) {
        guard model.commandPalette.isOpen else { return }
        pending = (result, alternate)
        if mayPresent(result) {
            // A sheet or an alert is lost while the palette is still closing (over a second), so it closes at once.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { dismiss() }
        } else {
            dismiss()
            runPending()
        }
    }

    /// Whether choosing it can show a sheet or an alert, rather than only change the panes.
    private func mayPresent(_ result: Result) -> Bool {
        switch result {
        case .entry(let entry): entry.id == SmartEntry.terminalLauncherID
        case .command(let command):
            [.find, .findAndReplace, .save, .newTerminal, .newTerminalWithOptions, .showTerminal, .newFile, .newFolder, .openFolder, .newWorkspace, .closeOtherPanes].contains(command) || PlanModel.menuGroups.joined().contains(command)
        case .task, .project: true
        }
    }

    private func runPending() {
        guard let pending else { return }
        let asPopup = pending.alternate ? alternateIsPopup(for: pending.result) : nil
        switch pending.result {
        case .entry(let entry): model.open(entry, asPopup: asPopup)
        case .command(let command): model.perform(command, asPopup: asPopup)
        case .task(let task): model.runTask(task)
        case .project(let project): model.openProject(project.id)
        }
        self.pending = nil
    }

    private func dismiss() {
        model.commandPalette.isOpen = false
    }
}
#endif
