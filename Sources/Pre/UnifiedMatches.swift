import AppKit
import EditorCore

@MainActor
struct UnifiedMatch: Identifiable {
    let id: CommandInvocation
    let title: String
    let category: String
    let run: () -> Void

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
                    return sameMenu && descriptor.title == item.title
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

    static func collect(_ roots: [URL]) -> [Self] {
        var files: [Self] = []
        for root in roots {
            let resolved = root.resolvingSymlinksInPath().standardizedFileURL
            guard let walker = FileManager.default.enumerator(at: resolved, includingPropertiesForKeys: [.isRegularFileKey],
                                                              options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in walker {
                if Task.isCancelled { return [] }
                if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                    files.append(Self(root: root, url: url, path: url.pathComponents.suffix(walker.level).joined(separator: "/")))
                }
            }
        }
        return files
    }
}

extension WorkspaceWindowModel {
    func matches(for text: String, menus: [UnifiedMatch], files: [QuickOpenFile]) -> [UnifiedMatch] {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix(":") {
            guard let buffer = activeEditorBuffer else {
                return [UnifiedMatch(id: CommandInvocation("goToLine.unavailable"),
                                     title: "No active file editor",
                                     category: "Go to Line") { NSSound.beep() }]
            }
            let total = max(buffer.lineIndex.lineCount, 1)
            let current = buffer.currentLineAndColumn
            let fileName = buffer.url.lastPathComponent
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

        let commandsOnly = text.hasPrefix("/")
        let query = (commandsOnly ? String(text.dropFirst()) : text).trimmingCharacters(in: .whitespaces)
        var ranked: [(Int, UnifiedMatch)] = []
        func add(_ match: UnifiedMatch, bonus: Int = 0) {
            if let score = CommandRegistry.score(query, in: match.title) {
                ranked.append((score + bonus, match))
            }
        }
        for command in menus { add(command) }
        if !query.isEmpty, let repo = git {
            for group in GitWorkspace.groups {
                for change in repo.changes(in: group) {
                    for command in GitFileCommand.available(in: group) {
                        add(UnifiedMatch(id: command.invocation(change.path, group: group),
                                         title: command.title + " " + change.path, category: "Git") {
                            self.run(command, path: change.path, group: group)
                        })
                    }
                }
            }
            for branch in repo.branches where branch != repo.status.branch {
                add(UnifiedMatch(id: CommandInvocation("git.switchBranch", ["branch": branch]),
                                 title: "Switch to " + branch, category: "Git") {
                    if self.git?.branches.contains(branch) == true { self.switchBranch(branch) }
                })
                add(UnifiedMatch(id: CommandInvocation("git.deleteBranch", ["branch": branch]),
                                 title: "Delete Branch " + branch + "…", category: "Git") {
                    if self.git?.branches.contains(branch) == true { self.deleteBranch(branch) }
                })
            }
        }
        if !commandsOnly {
            let list = sidebarList(source: fixture?.rawValue ?? SidebarSource.workspace)
            for entry in list.persistent + list.recent {
                add(UnifiedMatch(id: CommandInvocation("openEntry", ["entryID": entry.id]), title: entry.title, category: "Sidebar") { self.open(entry) }, bonus: 4)
            }
            if !query.isEmpty {
                for file in files {
                    guard let score = CommandRegistry.score(query, in: file.path) else { continue }
                    let match = UnifiedMatch(id: CommandInvocation("file.open", ["path": file.url.path]), title: file.path,
                                             category: file.root.lastPathComponent) {
                        self.openFile(file.url, relativeTo: file.root)
                    }
                    ranked.append((score, match))
                }
            }
        }
        ranked.sort {
            if $0.0 != $1.0 { return $0.0 > $1.0 }
            if $0.1.title != $1.1.title { return $0.1.title < $1.1.title }
            return $0.1.category < $1.1.category
        }
        var result = ranked.map(\.1)
        if !commandsOnly, let root = mainFolder, let url = CommandRegistry.newFile(query, under: root) {
            result.append(UnifiedMatch(id: CommandInvocation("file.create", ["relativePath": query]), title: "Create " + query, category: "File") {
                guard CommandRegistry.newFile(query, under: root) == url else { NSSound.beep(); return }
                do {
                    try Data().write(to: url, options: .withoutOverwriting)
                    self.openFile(url, relativeTo: root)
                } catch { NSApp.presentError(error) }
            })
        }
        return result
    }
}
