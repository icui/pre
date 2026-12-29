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
    @State private var query = ""
    @State private var selection = 0
    /// Runs once the palette has closed.
    @State private var pending: Result?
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

    private var results: [Result] {
        var entries = model.sidebarList(limitVisibleRows: false).visibleEntries
        let hasUnread = entries.contains(where: \.isUnread)
        var seen = Set(entries.map(\.id))
        if !query.isEmpty {
            for listing in model.listings.values {
                guard case .loaded(let items) = listing else { continue }
                for item in items {
                    let entry = model.entry(for: item.node.url, isDirectory: item.node.isDirectory)
                    if seen.insert(entry.id).inserted { entries.append(entry) }
                }
            }
        }
        let commands = IPadModel.menuCommands.filter {
            // Checking nextUnreadEntry would rank the same sidebar again.
            if $0 == .nextUnread { return hasUnread }
            return model.available($0)
                && !($0 == .home && seen.contains(SmartEntry.homeID))
                && !($0 == .settings && seen.contains(SmartEntry.settingsID))
                && !($0 == .userGuide && seen.contains(SmartEntry.userGuide.id))
                && !($0 == .showHistory && seen.contains(SmartEntry.historyID))
        }
        // Running a task by its label, as ⌘L does on the Mac.
        let tasks = model.tasksCatalog.workspaceAndDetected.map(Result.task)
        let projects = model.library.projects
            .filter { $0.id != model.selectedProject || model.workspace == nil }
            .map(Result.project)
        let choices = entries.map(Result.entry) + projects + commands.map(Result.command) + tasks
        let explicitlyRunningTask = query.lowercased().hasPrefix("run task")
        return choices.compactMap { choice -> (Int, Result)? in
            let direct = CommandRegistry.score(query, in: choice.title)
            if case .task = choice, !query.isEmpty {
                let prefixed = explicitlyRunningTask ? CommandRegistry.score(query, in: "Run Task " + choice.title) : nil
                return [direct, prefixed].compactMap { $0 }.max().map { ($0 + 5, choice) }
            }
            return direct.map { ($0, choice) }
        }.sorted { $0.0 > $1.0 }.map { $0.1 }
    }

    var body: some View {
        let matches = results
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
                    .onChange(of: query) { selection = 0 }
                    .onKeyPress(.downArrow) {
                        selection = min(selection + 1, max(0, matches.count - 1))
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        selection = max(0, selection - 1)
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        dismiss()
                        return .handled
                    }
                    .onSubmit {
                        if matches.indices.contains(selection) { choose(matches[selection]) }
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

            if matches.isEmpty {
                ContentUnavailableView.search(text: query)
                    .frame(height: 180)
            } else {
                ScrollViewReader { proxy in
                    List {
                        ForEach(Array(matches.enumerated()), id: \.element.id) { index, match in
                            Button {
                                choose(match)
                            } label: {
                                row(for: match)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(.rect)
                            }
                            .foregroundStyle(.primary)
                            .accessibilityAddTraits(index == selection ? .isSelected : [])
                            .listRowInsets(EdgeInsets(top: 0, leading: 18, bottom: 0, trailing: 18))
                            .listRowSeparator(.hidden)
                            .listRowBackground(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(index == selection ? Color.accentColor.opacity(0.18) : .clear)
                                    .padding(.horizontal, 8)
                            )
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
            if let root = model.workspace?.root { model.loadFolder(root) }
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
            SmartEntryLabel(entry: model.decorated(entry), selected: false, emphasized: false)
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

    private func choose(_ result: Result) {
        pending = result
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
            command == .save || command == .newTerminalWithOptions || PlanModel.menuGroups.joined().contains(command)
        case .task, .project: true
        }
    }

    private func runPending() {
        switch pending {
        case .entry(let entry): model.open(entry)
        case .command(let command): model.perform(command)
        case .task(let task): model.runTask(task)
        case .project(let project): model.openProject(project.id)
        case nil: break
        }
        pending = nil
    }

    private func dismiss() {
        model.commandPalette.isOpen = false
    }
}
#endif
