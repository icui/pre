import EditorCore
import PreHostClient
import PreWorkspaceUI
import SwiftUI

public extension SmartEntry {
    /// A file on a host: in a branch's worktree there, or anywhere else.
    struct HostFile: Hashable, Sendable {
        public let host: UUID
        /// Nil for a file outside a branch's worktree.
        public let branch: String?
        /// In the worktree, or `/…` or `~/…` for a file elsewhere on the host.
        public let path: String

        public init(host: UUID, branch: String?, path: String) {
            self.host = host
            self.branch = path.hasPrefix("/") || path.hasPrefix("~/") ? nil : branch
            self.path = path
        }

        public init(_ place: HostBranchPlace, path: String) { self.init(host: place.host, branch: place.branch, path: path) }

        /// Branch names have slashes, so the name is escaped.
        public init?(_ id: String) {
            if id.hasPrefix("branch-diff/") {
                let parts = id.split(separator: "/", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
                guard parts.count == 4, let host = UUID(uuidString: parts[1]), let branch = parts[2].removingPercentEncoding else { return nil }
                self.init(host: host, branch: branch, path: parts[3])
            } else {
                let parts = id.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
                guard parts.count == 3, parts[0] == "host-file", let host = UUID(uuidString: parts[1]) else { return nil }
                self.init(host: host, branch: nil, path: parts[2])
            }
        }

        public var isOutside: Bool { branch == nil }
        public var place: HostBranchPlace? { branch.map { HostBranchPlace(host: host, branch: $0) } }
        public var defaultMode: FileViewMode { isOutside ? .hostFile : .hostChanges }
        /// Opens as a preview of the whole file rather than as text.
        public var isBinaryPreview: Bool { FilePreviewCatalog.builtIn.isBinaryPreviewFile(URL(filePath: path)) }

        /// Where the file would be here. For one outside, only its name and type mean anything.
        public func url(in root: URL) -> URL {
            isOutside ? URL(filePath: path.hasPrefix("~") ? "/" + path : path, directoryHint: .notDirectory)
                : root.appending(path: path, directoryHint: .notDirectory)
        }

        public var entry: SmartEntry {
            guard let branch else { return SmartEntry(id: "host-file/\(host)/\(path)", kind: .diff, title: path, detail: "Remote File") }
            let escaped = branch.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? branch
            return SmartEntry(id: "branch-diff/\(host)/\(escaped)/\(path)", kind: .diff, title: path, detail: "Changes on \(branch)")
        }
    }
}

/// A file as it is on a host, read only: its text, its uncommitted changes or its preview. Text stays in memory; a
/// binary file is previewed from a temporary copy.
public struct HostFilePane<FileText: View, Preview: View, BinaryPreview: View, Diff: View>: View {
    private let file: SmartEntry.HostFile
    private let mode: FileViewMode
    @ObservedObject private var state: HostBranchChanges
    @ObservedObject private var sync: HostBranchSync
    private let root: URL
    private let openLocal: (() -> Void)?
    private let text: (String, HostBranchChanges.ShownFile?) -> FileText
    private let preview: (String) -> Preview
    private let binaryPreview: (URL) -> BinaryPreview
    private let diff: (SplitDiffDocument) -> Diff
    @State private var requests = 0

    private struct LoadKey: Hashable {
        let file: SmartEntry.HostFile
        let isDiff: Bool
        let requests: Int
        let link: UUID?
        let ended: Int
    }

    /// A refresh anywhere can drop the changes shown, so they're read again after each one.
    private struct ChangesKey: Hashable {
        let file: SmartEntry.HostFile
        let isWaiting: Bool
        let revision: CommitID?
    }

    /// `openLocal` opens the file here, when this branch is checked out and has one.
    public init(_ file: SmartEntry.HostFile, mode: FileViewMode, state: HostBranchChanges, sync: HostBranchSync, root: URL, openLocal: (() -> Void)?,
                @ViewBuilder text: @escaping (String, HostBranchChanges.ShownFile?) -> FileText,
                @ViewBuilder preview: @escaping (String) -> Preview,
                @ViewBuilder binaryPreview: @escaping (URL) -> BinaryPreview,
                @ViewBuilder diff: @escaping (SplitDiffDocument) -> Diff) {
        self.file = file
        self.mode = mode
        self.state = state
        self.sync = sync
        self.root = root
        self.openLocal = openLocal
        self.text = text
        self.preview = preview
        self.binaryPreview = binaryPreview
        self.diff = diff
    }

    /// The place, while its changes are shown.
    private var changes: HostBranchPlace? { mode == .hostChanges ? file.place : nil }
    private var shown: HostBranchChanges.ShownFile? { state.shownFiles[file] }
    private var read: HostBranchChanges.FileRead? { state.read(file) }
    private var isLoading: Bool { changes.map { state.refreshing.contains($0) } ?? (read?.isLoading == true) }

    public var body: some View {
        if let host = sync.hosts.list.hosts.first(where: { $0.id == file.host }) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Label([host.name, file.branch, "Read Only"].compactMap { $0 }.joined(separator: " · "), systemImage: "server.rack").lineLimit(1)
                    Spacer(minLength: 8)
                    if isLoading { ProgressView().controlSize(.small) }
                    if let openLocal { Button("Open Local File", action: openLocal) }
                    Button("Refresh", systemImage: "arrow.clockwise") { requests += 1 }
                        .labelStyle(.iconOnly).disabled(isLoading).help("Check \(host.name) again")
                }
                .buttonStyle(.borderless)
                .font(.callout)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                if changes == nil, read?.isTruncated == true { Text("Showing the first 1 MB.").font(.callout).foregroundStyle(.secondary) }
                Divider()
                Group {
                    if let changes { changesContent(changes, host) } else { fileContent(host) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .task(id: LoadKey(file: file, isDiff: changes != nil, requests: requests, link: shown?.request, ended: file.isOutside ? 0 : sync.workEnded[host.id] ?? 0)) {
                if let changes { await state.refresh(changes.branch, sync: sync, root: root, host: host) } else { await state.readFile(file, sync: sync, root: root, host: host) }
            }
            .task(id: ChangesKey(file: file, isWaiting: changes == nil || isLoading, revision: changes.flatMap { state.lists[$0]?.revision })) {
                guard let changes, !isLoading else { return }
                await state.load(file.path, in: changes.branch, sync: sync, root: root, host: host)
            }
        } else {
            ContentUnavailableView("Host Unavailable", systemImage: "server.rack", description: Text("This host is no longer in Settings › Hosts."))
        }
    }

    @ViewBuilder private func changesContent(_ place: HostBranchPlace, _ host: ExecutionHostProfile) -> some View {
        if let change = state.change(file.path, in: place) {
            ChangeDiffDocument(change: change, content: diff)
        } else if let omission = state.omission(file.path, in: place) {
            ContentUnavailableView("Can’t Show These Changes", systemImage: "eye.slash", description: Text("\(omission.label). Choose Remote File above to read it."))
        } else if let problem = state.problems[place] {
            failure(problem, host)
        } else if let list = state.lists[place], !isLoading, !list.entries.contains(where: { $0.path == file.path }) {
            if list.count > list.entries.count {
                ContentUnavailableView("Can’t Show These Changes", systemImage: "eye.slash",
                                       description: Text("\(host.name) has too many changed files to list this one. Choose Remote File above to read it."))
            } else {
                ContentUnavailableView("No Uncommitted Changes", systemImage: "checkmark.circle", description: Text("Choose Remote File above to read the file."))
            }
        } else { ProgressView() }
    }

    @ViewBuilder private func fileContent(_ host: ExecutionHostProfile) -> some View {
        if let contents = read?.text {
            if mode == .hostPreview { preview(contents) } else { text(contents, shown) }
        } else if let copy = read?.copy {
            binaryPreview(copy.url)
        } else if let problem = read?.problem, read?.isLoading != true {
            failure(problem, host)
        } else if let progress = read?.progress {
            ProgressView("Downloading from \(host.name)…", value: progress).frame(maxWidth: 240).padding()
        } else { ProgressView() }
    }

    private func failure(_ problem: String, _ host: ExecutionHostProfile) -> some View {
        ContentUnavailableView {
            Label("Can’t Show the File on \(host.name)", systemImage: "exclamationmark.triangle")
        } description: { Text(problem) } actions: { Button("Try Again") { requests += 1 } }
    }
}

/// The modes other than the current one, for a header's compact menu.
public struct FileModeMenuItems: View {
    let modes: [FileViewMode]
    @Binding var selection: FileViewMode

    public init(modes: [FileViewMode], selection: Binding<FileViewMode>) {
        self.modes = modes
        _selection = selection
    }

    public var body: some View {
        ForEach(modes.filter { $0 != selection }, id: \.self) { mode in
            Button("Show \(mode.rawValue)", systemImage: mode.symbol) { selection = mode }
        }
    }
}

public extension FileViewMode {
    /// The views of a host's file. One outside a branch's worktree has no changes to show.
    static func hostModes(canPreview: Bool, isOutside: Bool = false) -> [FileViewMode] {
        [.hostFile] + (isOutside ? [] : [.hostChanges]) + (canPreview ? [.hostPreview] : [])
    }
}
