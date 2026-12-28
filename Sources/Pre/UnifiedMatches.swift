import AppKit
import EditorCore
import PreWorkspaceUI

@MainActor
struct UnifiedMatch: Identifiable {
    let id: CommandInvocation
    let title: String
    let category: String
    let run: () -> Void
    /// Invoked on ⌥↩ or ⌥-click (alternate placement: popup vs. pane).
    var runAlternate: (() -> Void)? = nil

    init(id: CommandInvocation, title: String, category: String,
         runAlternate: (() -> Void)? = nil, run: @escaping () -> Void) {
        self.id = id
        self.title = title
        self.category = category
        self.run = run
        self.runAlternate = runAlternate
    }

    /// Include enabled native and dynamically generated menu items as well as registered
    /// commands. Invoke the original item so responder-chain validation and routing survive.
    static func menuItems(_ menu: NSMenu, path: [String] = []) -> [Self] {
        menu.update()
        var matches: [Self] = []
        for item in menu.items where !item.isHidden && !item.title.isEmpty {
            let names = path + [item.title]
            if let submenu = item.submenu {
                matches += menuItems(submenu, path: names)
            } else if item.isEnabled, item.action != nil {
                let category = path.first
                let registered = EditorCommand.allCases.first { command in
                    let descriptor = command.descriptor
                    let sameMenu = descriptor.category == category ||
                        (category == "Workspace" && ["Sidebar", "Git"].contains(descriptor.category))
                    let commandMenu = path.count == 1 || path == ["Edit", "Find"] || path == ["Plan", "Step Status"]
                    return commandMenu && sameMenu && descriptor.title == item.title
                }
                let id = registered.map { CommandInvocation($0.rawValue) }
                    ?? CommandInvocation("menu.perform", ["path": names.joined(separator: " › ")])
                matches.append(Self(id: id, title: item.title,
                                    category: path.joined(separator: " › ")) {
                    menu.update()
                    let index = menu.index(of: item)
                    guard index >= 0, item.isEnabled else { return }
                    menu.performActionForItem(at: index)
                })
            }
        }
        return matches
    }
}

struct QuickOpenFile: Sendable {
    let root: URL
    let url: URL
    let path: String
    var isFolder = false

    /// Files under `roots`, and their folders too when `folders` is true.
    static func collect(_ roots: [URL], folders: Bool = false) -> [Self] {
        var files: [Self] = []
        for root in roots {
            let resolved = root.resolvingSymlinksInPath().standardizedFileURL
            guard let walker = FileManager.default.enumerator(at: resolved, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                                                              options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in walker {
                if Task.isCancelled { return [] }
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
                let path = url.pathComponents.suffix(walker.level).joined(separator: "/")
                if values?.isRegularFile == true {
                    files.append(Self(root: root, url: url, path: path))
                } else if folders, values?.isDirectory == true {
                    files.append(Self(root: root, url: url, path: path + "/", isFolder: true))
                }
            }
        }
        return files
    }

    /// The file (or, with `folders`, folder) named exactly by `text`: relative to a root,
    /// prefixed with a root's name, or an absolute or `~/…` path anywhere on disk. Checked
    /// directly, so it doesn't wait for `collect`. Pasted quotes, backslash-escaped spaces and
    /// trailing newlines are accepted. A path outside every root gets its full path as `path`.
    static func exact(_ text: String, roots: [URL], folders: Bool = false) -> Self? {
        var query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.count > 1, let quote = query.first, "\"'".contains(quote), query.last == quote {
            query = String(query.dropFirst().dropLast())
        }
        query = query.replacingOccurrences(of: "\\ ", with: " ")
        guard !query.isEmpty else { return nil }
        func match(_ url: URL, root: URL, path: String) -> Self? {
            var isDirectory: ObjCBool = false
            guard !path.isEmpty, FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return nil }
            if !isDirectory.boolValue { return Self(root: root, url: url, path: path) }
            guard folders else { return nil }
            return Self(root: root, url: url, path: path.hasSuffix("/") ? path : path + "/", isFolder: true)
        }
        let expanded = (query as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            let url = URL(fileURLWithPath: expanded).standardizedFileURL
            // A lone `/` browses commands in the command bar, so the disk root never matches.
            guard url.path != "/" else { return nil }
            let resolved = url.resolvingSymlinksInPath().path
            for root in roots {
                let rootPath = root.resolvingSymlinksInPath().standardizedFileURL.path + "/"
                if resolved.hasPrefix(rootPath) {
                    return match(url, root: root, path: String(resolved.dropFirst(rootPath.count)))
                }
            }
            return match(url, root: url.deletingLastPathComponent(), path: url.path)
        }
        for root in roots {
            var relatives = [query]
            let name = root.lastPathComponent + "/"
            if query.hasPrefix(name) { relatives.append(String(query.dropFirst(name.count))) }
            let rootPath = root.standardizedFileURL.path + "/"
            for relative in relatives {
                let url = root.appendingPathComponent(relative).standardizedFileURL
                if url.path.hasPrefix(rootPath), let found = match(url, root: root, path: String(url.path.dropFirst(rootPath.count))) {
                    return found
                }
            }
        }
        return nil
    }
}

extension WorkspaceWindowModel {
    func searchableCommands(nativeItems: [UnifiedMatch], terminalFocused: Bool) -> [UnifiedMatch] {
        // Deduplicate Tasks menu items for individual task definitions so they appear once
        // with their explicit "Task · Workspace" / "Task · Global" source label.
        let taskLabels = Set(tasksCatalog.tasks.map(\.label))
        var commandItems = nativeItems.filter { item in
            item.id.commandID == "menu.perform" && !(item.category == "Tasks" && taskLabels.contains(item.title))
        }
        // Registered commands are discoverable independently of the native menu bridge.
        for command in EditorCommand.allCases where available(command, entry: selectedEntry, terminalFocused: terminalFocused) {
            let alternate: (() -> Void)? = command.supportsPopupBinding ? { [weak self] in
                guard let self else { return }
                let utilityEntry: SmartEntry? = switch command {
                case .settings: self.entry(id: SmartEntry.settingsID) ?? .settings()
                case .findInFiles: self.entry(id: SmartEntry.findID) ?? .find()
                case .userGuide: .userGuide
                default: nil
                }
                let defaultPopup = utilityEntry.map { self.opensAsPopup($0) } ?? false
                _ = self.perform(command, asPopup: !defaultPopup)
            } : nil
            commandItems.append(UnifiedMatch(id: CommandInvocation(command.rawValue),
                                             title: command.descriptor.title,
                                             category: command.descriptor.category,
                                             runAlternate: alternate) { [weak self] in
                _ = self?.perform(command)
            })
        }

        return commandItems
    }

    /// A bare line number (`42`, `42:7`) puts Go to Line first while a file is open, so ⌘L,
    /// a number and Return works like Xcode's Go to Line; other matches follow.
    func matches(for text: String, menus: [UnifiedMatch], files: [QuickOpenFile]) -> [UnifiedMatch] {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let others = rankedMatches(for: text, menus: menus, files: files)
        guard activeEditorBuffer != nil, trimmed.first?.isNumber == true,
              GoToLineTarget.parse(trimmed) != nil else { return others }
        return rankedMatches(for: ":" + trimmed, menus: menus, files: files) + others
    }

    private func rankedMatches(for text: String, menus: [UnifiedMatch], files: [QuickOpenFile]) -> [UnifiedMatch] {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("$") {
            let command = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
            guard mainFolder != nil else {
                return [UnifiedMatch(id: CommandInvocation("terminal.unavailable"),
                                     title: "Open a folder to run commands", category: "Terminal") { NSSound.beep() }]
            }
            guard !command.isEmpty else {
                return [UnifiedMatch(id: CommandInvocation("terminal.hint"),
                                     title: "Type a command to run in a new terminal", category: "Terminal") { NSSound.beep() }]
            }
            return [UnifiedMatch(id: CommandInvocation("runInTerminal", ["command": command]),
                                 title: "Run “\(command)” in Terminal",
                                 category: "Terminal · \(mainFolder?.lastPathComponent ?? "")") { [weak self] in
                self?.runInTerminal(command)
            }]
        }
        if trimmed.hasPrefix(":") {
            guard let buffer = activeEditorBuffer else {
                return [UnifiedMatch(id: CommandInvocation("goToLine.unavailable"),
                                     title: "No active file editor",
                                     category: "Go to Line") { NSSound.beep() }]
            }
            let total = max(buffer.lineIndex.lineCount, 1)
            let current = buffer.currentLineAndColumn
            let fileName = buffer.displayName
            if let target = GoToLineTarget.parse(trimmed) {
                let clampedLine = max(1, min(total, target.line))
                let title = target.column.map { "Go to Line \(clampedLine), Column \($0)" }
                    ?? "Go to Line \(clampedLine)"
                var args = ["line": "\(clampedLine)"]
                if let col = target.column { args["column"] = "\(col)" }
                return [UnifiedMatch(id: CommandInvocation("goToLine", args),
                                     title: title,
                                     category: "\(fileName) · lines 1–\(total)") {
                    self.goToLine(target, in: buffer)
                }]
            }
            let rest = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
            let title = rest.isEmpty
                ? "Type a line number (1–\(total))"
                : "Enter a line number, e.g. :\(current.line) or :\(current.line):1"
            return [UnifiedMatch(id: CommandInvocation("goToLine.hint"),
                                 title: title,
                                 category: "\(fileName) · line \(current.line) of \(total)") {
                NSSound.beep()
            }]
        }

        let roots = [mainFolder].compactMap { $0 } + folders.references
        let exact = QuickOpenFile.exact(text, roots: roots, folders: true)
        // A leading slash limits matches to commands, unless the text is an existing absolute path.
        let commandsOnly = text.hasPrefix("/") && exact == nil
        let query = (commandsOnly ? String(text.dropFirst()) : text).trimmingCharacters(in: .whitespaces)
        var ranked: [(Int, UnifiedMatch)] = []
        func add(_ match: UnifiedMatch, bonus: Int = 0) {
            if let score = CommandRegistry.score(query, in: match.title) {
                ranked.append((score + bonus, match))
            }
        }

        let findID = CommandInvocation(EditorCommand.find.rawValue)
        let findInFilesID = CommandInvocation(EditorCommand.findInFiles.rawValue)
        var helpTitles: Set<String> = []
        if !query.isEmpty {
            for topic in guideLibrary.topics {
                if let score = topic.score(query) {
                    helpTitles.insert(topic.title)
                    ranked.append((score, UnifiedMatch(id: CommandInvocation(topic.commandID),
                        title: topic.title, category: "Help",
                        runAlternate: { self.showGuide(topic: topic, asPopup: !self.opensAsPopup(.userGuide)) }) {
                        self.showGuide(topic: topic)
                    }))
                }
            }
        }

        for command in menus {
            if command.category == "Help", helpTitles.contains(command.title) { continue }
            let bonus = !query.isEmpty && (command.id == findID || command.id == findInFilesID) ? 6 : 0
            add(command, bonus: bonus)
        }

        // User-defined tasks (workspace overrides global on duplicate label), showing source.
        if mainFolder != nil {
            for task in tasksCatalog.tasks {
                let match = UnifiedMatch(
                    id: CommandInvocation("task.run", ["label": task.label, "source": task.source.rawValue]),
                    title: task.label,
                    category: "Task · \(task.source.displayName)"
                ) { [weak self] in
                    self?.runTask(task)
                }
                let directScore = CommandRegistry.score(query, in: task.label)
                let prefixedScore = CommandRegistry.score(query, in: "Run Task " + task.label)
                if let best = [directScore, prefixedScore].compactMap({ $0 }).max() {
                    ranked.append((best + (query.isEmpty ? 0 : 5), match))
                }
            }
        }

        // New Chat with each provider (its last-used model) and with each model shown in the picker.
        let chatProviders: [ChatProvider] = mainFolder == nil ? [] : [.claude, .codex, .antigravity]
        for provider in chatProviders {
            add(UnifiedMatch(id: CommandInvocation(EditorCommand.newChat.rawValue, ["provider": provider.rawValue]),
                             title: NewChatCommand.title(provider: provider), category: "Chat",
                             runAlternate: { [weak self] in
                let last = self?.chats.lastChoice(for: provider)
                self?.newChat(asPopup: true, provider: provider, model: last?.model, effort: last?.effort)
            }) { [weak self] in
                let last = self?.chats.lastChoice(for: provider)
                self?.newChat(provider: provider, model: last?.model, effort: last?.effort)
            })
            let store = AgentModelStore.shared
            for model in store.models(for: provider) where store.shows(model, for: provider) {
                add(UnifiedMatch(id: CommandInvocation(EditorCommand.newChat.rawValue,
                                                       ["provider": provider.rawValue, "model": model.value]),
                                 title: NewChatCommand.title(provider: provider, model: model), category: "Chat",
                                 runAlternate: { [weak self] in
                    self?.newChat(asPopup: true, provider: provider, model: model.value)
                }) { [weak self] in
                    self?.newChat(provider: provider, model: model.value)
                })
            }
        }

        if !query.isEmpty, let repo = git {
            for group in GitWorkspace.groups {
                for change in repo.changes(in: group) {
                    for command in GitFileCommand.available(in: group, canTrashUntracked: repo.canTrashUntracked) {
                        add(UnifiedMatch(id: command.invocation(change.path, group: group),
                                         title: command.title + " " + change.path, category: "Git") {
                            self.run(command, path: change.path, group: group)
                        })
                    }
                }
            }
            for branch in repo.branches where branch != repo.status.branch {
                if !isCommittingRemoteChanges {
                    add(UnifiedMatch(id: CommandInvocation("git.switchBranch", ["branch": branch]),
                                     title: "Switch to " + branch, category: "Git") {
                        if self.git?.branches.contains(branch) == true { self.switchBranch(branch) }
                    })
                }
                if repo.operation == nil, !isCommittingRemoteChanges {
                    add(UnifiedMatch(id: CommandInvocation("git.mergeBranch", ["branch": branch]),
                                     title: "Merge " + branch + " into " + repo.status.branch, category: "Git") {
                        if self.git?.branches.contains(branch) == true { self.mergeBranch(branch) }
                    })
                }
                add(UnifiedMatch(id: CommandInvocation("git.deleteBranch", ["branch": branch]),
                                 title: "Delete Branch " + branch + "…", category: "Git") {
                    if self.git?.branches.contains(branch) == true { self.deleteBranch(branch) }
                })
            }
            for worktree in repo.worktrees where !worktree.isBare && !worktree.isPrunable && !worktree.matches(folder: repo.root) {
                add(UnifiedMatch(id: CommandInvocation("git.openWorktree", ["path": worktree.path]),
                                 title: "Open Worktree " + worktree.name,
                                 category: "Worktrees · " + worktree.displayRef) { [weak self] in
                    self?.openWorktree(worktree)
                })
            }
        }
        if !commandsOnly {
            let list = sidebarList(source: fixture?.rawValue ?? SidebarSource.workspace, limitVisibleRows: false)
            let historyIDs = Set(terminalHistory.map(\.id))
            for history in terminalHistory {
                let match = UnifiedMatch(id: CommandInvocation("openEntry", ["entryID": history.id]),
                    title: history.command ?? history.title, category: "Terminal History · " + history.closed.formatted(),
                    runAlternate: {
                        self.open(history.entry, fromCommandBar: true, asPopup: !self.opensAsPopup(history.entry, fromCommandBar: true))
                    }) {
                        self.open(history.entry, fromCommandBar: true)
                    }
                if let score = CommandRegistry.score(query, in: match.title) {
                    ranked.append((score, match))
                } else if !query.isEmpty && (history.output.localizedCaseInsensitiveContains(query)
                    || history.directory.path.localizedCaseInsensitiveContains(query)) {
                    ranked.append((0, match))
                }
            }
            for entry in list.persistent + list.recent where !historyIDs.contains(entry.id) {
                add(UnifiedMatch(id: CommandInvocation("openEntry", ["entryID": entry.id]), title: entry.title, category: "Sidebar",
                                 runAlternate: {
                    self.open(entry, asConfigured: true, fromCommandBar: true, asPopup: !self.opensAsPopup(entry, fromCommandBar: true))
                }) { self.open(entry, asConfigured: true, fromCommandBar: true) }, bonus: 4)
            }
            func fileMatch(_ file: QuickOpenFile) -> UnifiedMatch {
                let outside = file.path.hasPrefix("/")
                let category = outside ? "Outside Workspace" : file.root.lastPathComponent
                return file.isFolder
                    ? UnifiedMatch(id: CommandInvocation("folder.open", ["path": file.url.path]), title: file.path,
                                   category: "Folder · " + category,
                                   runAlternate: {
                        let entry = self.folderEntry(file.url)
                        self.openFolder(file.url, fromCommandBar: true, asPopup: !self.opensAsPopup(entry, fromCommandBar: true))
                    }) {
                        self.openFolder(file.url, fromCommandBar: true)
                    }
                    : UnifiedMatch(id: CommandInvocation("file.open", ["path": file.url.path]), title: file.path,
                                   category: category,
                                   runAlternate: {
                        let entry = SmartEntry.file(file.url, relativeTo: outside ? nil : file.root)
                        self.openFile(file.url, relativeTo: outside ? nil : file.root, fromCommandBar: true,
                                      asPopup: !self.opensAsPopup(entry, fromCommandBar: true))
                    }) {
                        self.openFile(file.url, relativeTo: outside ? nil : file.root, fromCommandBar: true)
                    }
            }
            if let exact {
                // Above every scored match, and shown before the folder scan finishes.
                ranked.append((Int.max, fileMatch(exact)))
            }
            if !query.isEmpty {
                for file in files where !(file.path == exact?.path && file.root == exact?.root) {
                    guard let score = CommandRegistry.score(query, in: file.path) else { continue }
                    ranked.append((score, fileMatch(file)))
                }
            }
        }
        ranked.sort {
            if $0.0 != $1.0 { return $0.0 > $1.0 }
            if $0.1.title != $1.1.title { return $0.1.title < $1.1.title }
            return $0.1.category < $1.1.category
        }

        let activeFind = activeFindController
        let findActions = CommandRegistry.findActions(
            for: query,
            commandsOnly: commandsOnly,
            canFindInPage: activeFind != nil,
            canFindInFiles: mainFolder != nil,
            inPageMatchCount: activeFind.map { controller in
                { term in
                    controller.countMatchesForUnifiedInput(pattern: term)
                }
            }
        )
        func makeFindMatch(_ action: UnifiedFindAction) -> UnifiedMatch? {
            switch action.command {
            case .find:
                guard let controller = activeFind else { return nil }
                let detail = action.matchCount?.summary ?? "Find in Page"
                let name = controller.findDisplayName ?? area.activeEntry.flatMap(entry(id:))?.title ?? "Page"
                return UnifiedMatch(id: action.invocation,
                                    title: action.title,
                                    category: "\(name) · \(detail)") { [weak self] in
                    guard let self, let target = self.activeFindController else { NSSound.beep(); return }
                    target.presentFind(query: action.query)
                }
            case .findInFiles:
                guard let root = mainFolder else { return nil }
                let scope = folders.references.isEmpty
                    ? root.lastPathComponent
                    : "\(root.lastPathComponent) +\(folders.references.count)"
                return UnifiedMatch(id: action.invocation,
                                    title: action.title,
                                    category: "\(scope) · Find in Files") { [weak self] in
                    self?.showFindInFiles(query: action.query)
                }
            default:
                return nil
            }
        }

        var result = findActions.filter(\.isExplicit).compactMap(makeFindMatch)
        result += ranked.map(\.1)
        result += findActions.filter { !$0.isExplicit }.compactMap(makeFindMatch)
        if !commandsOnly, let root = mainFolder, let url = CommandRegistry.newFile(query, under: root) {
            result.append(UnifiedMatch(id: CommandInvocation("file.create", ["relativePath": query]), title: "Create " + query, category: "File") {
                guard CommandRegistry.newFile(query, under: root) == url else { NSSound.beep(); return }
                _ = self.createFile(named: query, in: root)
            })
        }
        // Free text can always start a chat; the composer shows the message and its context before Send.
        if !commandsOnly, !query.isEmpty {
            result.append(UnifiedMatch(id: CommandInvocation(EditorCommand.newChat.rawValue, ["prompt": query]),
                                       title: "Ask in New Chat: “\(query)”", category: "Chat") { [weak self] in
                self?.newChat(prompt: query)
            })
        }
        return result
    }
}
