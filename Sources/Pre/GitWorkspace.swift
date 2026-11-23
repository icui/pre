import EditorCore
import SwiftUI

struct GitWorkspace: Equatable {
    let root: URL
    let status: GitStatus
    let commits: [SmartEntry]

    let badges: [String: String]

    init(root: URL, status: GitStatus, commits: [SmartEntry]) {
        self.root = root
        self.status = status
        self.commits = commits
        self.badges = Dictionary(status.changes.map {
            (root.appending(path: $0.path).standardizedFileURL.path, String([$0.index, $0.worktree]))
        }, uniquingKeysWith: { first, _ in first })
    }

    var changes: SmartEntry { .changes(count: status.changes.count) }

    func diffs(_ group: String) -> [SmartEntry] {
        status.changes.compactMap { change in
            let matches = switch group {
            case "Conflicts": change.conflicted
            case "Untracked": change.worktree == "?"
            case "Staged": !change.conflicted && change.index != "."
            default: !change.conflicted && change.worktree != "." && change.worktree != "?"
            }
            guard matches else { return nil }
            return SmartEntry(id: "git-diff/" + group + "/" + change.path, kind: .diff,
                              title: change.path, detail: group)
        }
    }

    static let groups = ["Conflicts", "Staged", "Unstaged", "Untracked"]
}

extension WorkspaceWindowModel {
    func gitCommand(_ args: [String], at folder: URL) async -> ProcessOutput {
        await runProcess("git", arguments: ["--literal-pathspecs", "--no-pager"] + args,
                         workingDirectory: folder, environmentAdditions: [
                            "GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0", "LC_ALL": "C"
                         ], refreshStatus: false)
    }

    func refreshGit() {
        gitRefresh?.cancel()
        guard let mainFolder else { return }
        gitRefresh = Task {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            let probe = await gitCommand(["rev-parse", "--show-toplevel"], at: mainFolder)
            guard !Task.isCancelled else { return }
            guard probe.outcome.isSuccess else {
                git = nil
                gitProblem = probe.stderrText.contains("not a git repository") ? "" : probe.stderrText
                return
            }
            let root = URL(filePath: String(probe.stdoutText.dropLast()))
            let result = await gitCommand(["status", "--porcelain=v2", "-z", "--branch", "-uall"], at: root)
            guard !Task.isCancelled else { return }
            guard result.outcome.isSuccess else { gitProblem = result.stderrText; return }
            let status = GitStatus(porcelain: result.stdout)
            var commits: [SmartEntry] = []
            if status.oid != "(initial)" {
                let log = await gitCommand(["log", "-5", "-z", "--format=%H%x00%s"], at: root)
                var fields = log.stdout.split(separator: 0, omittingEmptySubsequences: false).makeIterator()
                while let hash = fields.next(), let subject = fields.next() {
                    let sha = String(decoding: hash, as: UTF8.self)
                    commits.append(.init(id: "git-commit/" + sha, kind: .commit,
                                         title: subject.isEmpty ? "Untitled commit" : String(decoding: subject, as: UTF8.self)))
                }
            }
            guard !Task.isCancelled else { return }
            gitProblem = ""
            git = GitWorkspace(root: root, status: status, commits: commits)
        }
    }

    func gitEntry(_ id: String) -> SmartEntry? {
        guard let git else { return nil }
        if id == git.changes.id { return git.changes }
        if id.hasPrefix("git-commit/") {
            let hash = id.dropFirst("git-commit/".count)
            guard [40, 64].contains(hash.count), hash.allSatisfy(\.isHexDigit) else { return nil }
            return git.commits.first { $0.id == id } ?? SmartEntry(id: id, kind: .commit, title: String(id.dropFirst(11).prefix(8)))
        }
        let parts = id.split(separator: "/", maxSplits: 2)
        guard parts.count == 3, parts[0] == "git-diff", GitWorkspace.groups.contains(String(parts[1])) else { return nil }
        return SmartEntry(id: id, kind: .diff, title: String(parts[2]), detail: String(parts[1]))
    }

    func patch(_ entry: SmartEntry, in repo: GitWorkspace) async -> String {
        let args: [String]
        let options = ["--no-color", "--no-ext-diff", "--no-textconv"]
        if entry.kind == .commit {
            args = ["show"] + options + [String(entry.id.dropFirst("git-commit/".count)), "--"]
        } else if entry.detail == "Untracked" {
            guard repo.status.changes.contains(where: { $0.path == entry.title && $0.worktree == "?" }) else { return "No differences." }
            args = ["diff", "--no-index"] + options + ["--", "/dev/null", entry.title]
        } else {
            let staged = entry.detail == "Staged"
            let change = repo.status.changes.first { $0.path == entry.title }
            let original = (staged ? change?.index : change?.worktree) == "R" ? change?.original : nil
            args = ["diff"] + options + (staged ? ["--cached"] : []) + ["--"] + [original, entry.title].compactMap { $0 }
        }
        let output = await gitCommand(args, at: repo.root)
        if !output.outcome.isSuccess && !(entry.detail == "Untracked" && output.outcome == .exited(1)) {
            return output.stderrText
        }
        if output.stdout.count > 512_000 {
            return String(decoding: output.stdout.prefix(512_000), as: UTF8.self) + "\n… Preview limited to 512 KB."
        }
        return output.stdout.isEmpty ? "No differences." : output.stdoutText
    }
}

private final class PatchContent: ObservableObject {
    @Published var text = ""
}

struct GitContent: View {
    let entry: SmartEntry
    @ObservedObject var model: WorkspaceWindowModel
    @StateObject private var patch = PatchContent()

    var body: some View {
        if let repo = model.git {
            if entry.kind == .changes {
                List {
                    Text([repo.status.branch, repo.status.branch == "(detached)" ? String(repo.status.oid.prefix(8)) : "",
                          repo.status.tracking.replacingOccurrences(of: "+", with: "Ahead ").replacingOccurrences(of: "-", with: "Behind ")].filter { !$0.isEmpty }.joined(separator: "  "))
                    if repo.status.changes.isEmpty { Text("Working tree clean") }
                    ForEach(GitWorkspace.groups, id: \.self) { group in
                        let entries = repo.diffs(group)
                        if !entries.isEmpty {
                            Section(group) {
                                ForEach(entries) { diff in
                                    Button(diff.title) { model.open(diff) }
                                        .contextMenu { Button("Open as Popup") { model.presentPopup(diff) } }
                                }
                            }
                        }
                    }
                }
            } else {
                ScrollView([.vertical, .horizontal]) {
                    Text(verbatim: patch.text).font(.body.monospaced()).textSelection(.enabled).padding()
                }
                .task(id: model.gitRevision) {
                    let text = await model.patch(entry, in: repo)
                    if !Task.isCancelled { patch.text = text }
                }
                .id(entry.id)
            }
        }
    }
}
