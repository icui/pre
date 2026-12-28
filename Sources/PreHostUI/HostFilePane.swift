import EditorCore
import PreHostClient
import PreWorkspaceUI
import SwiftUI

/// A file as it is in a host's synced copy, read only: its text, its changes for the file here, or
/// its preview. Contents stay in memory.
public struct HostFilePane<FileText: View, Preview: View, Diff: View>: View {
    private let ref: SmartEntry.RemoteDiff
    private let entryID: SmartEntry.ID
    private let mode: FileViewMode
    @ObservedObject private var state: RemoteChangesState
    @ObservedObject private var sync: HostSync
    private let context: RemoteChangesContext
    private let whenSame: (() -> Void)?
    private let openLocal: (() -> Void)?
    private let text: (String, RemoteChangesState.ShownFile?) -> FileText
    private let preview: (String) -> Preview
    private let diff: (SplitDiffDocument) -> Diff
    @State private var loaded: Request?

    /// What the pane was last asked for; another host or another click on a link loads again.
    private struct Request: Hashable {
        let host: UUID
        let link: UUID?
    }

    private struct LoadKey: Hashable {
        let request: Request
        let refresh: RemoteChangesState.RefreshKey
    }

    /// `whenSame` runs once the host turns out to have nothing different, for a file that can be
    /// shown from here instead. Otherwise the pane offers `openLocal`, when there is a file here.
    public init(_ ref: SmartEntry.RemoteDiff, entryID: SmartEntry.ID, mode: FileViewMode, state: RemoteChangesState,
                sync: HostSync, context: RemoteChangesContext, whenSame: (() -> Void)?, openLocal: (() -> Void)?,
                @ViewBuilder text: @escaping (String, RemoteChangesState.ShownFile?) -> FileText,
                @ViewBuilder preview: @escaping (String) -> Preview,
                @ViewBuilder diff: @escaping (SplitDiffDocument) -> Diff) {
        self.ref = ref
        self.entryID = entryID
        self.mode = mode
        self.state = state
        self.sync = sync
        self.context = context
        self.whenSame = whenSame
        self.openLocal = openLocal
        self.text = text
        self.preview = preview
        self.diff = diff
    }

    /// The link or choice that shows this host's version, if one did.
    private var shown: RemoteChangesState.ShownFile? {
        state.shownFiles[ref.path].flatMap { $0.host == ref.host ? $0 : nil }
    }
    private var request: Request { Request(host: ref.host, link: shown?.request) }
    private var host: ExecutionHostProfile? { sync.hostsWithSyncedFolder(root: context.root).first { $0.id == ref.host } }
    private var isCurrent: Bool { state.hasCurrentList(sync, root: context.root, host: ref.host) }
    private var isListed: Bool { isActive && state.entries.contains { $0.path == ref.path } }
    private var isActive: Bool { state.activeProfile?.id == ref.host }
    private var omission: String? {
        isActive ? state.omitted.first { $0.path == ref.path }?.reason.label : nil
    }
    private var isSame: Bool { isCurrent && !isListed && omission == nil && !state.isTruncated }

    public var body: some View {
        if let host {
            let key = LoadKey(request: request, refresh: .init(sync, root: context.root, host: host.id))
            VStack(spacing: 0) {
                header(host)
                Divider()
                content(host).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .task(id: key) {
                // Another host's file may be open too; a sync here doesn't take the list away from it.
                guard loaded != key.request || isActive else { return }
                loaded = key.request
                await load(host, key: key.refresh, force: false)
            }
            .task(id: state.contentRevision) {
                guard isListed else { return }
                await state.loadDiff(ref.path, drafts: context.drafts)
            }
            // Working Changes may be closed, so compare again here on opening and after local edits.
            .task(id: context.localRevision) { if isActive { await state.compare(context.drafts()) } }
            .onChange(of: isSame, initial: true) { if isSame { whenSame?() } }
            .modifier(MoveHereQuestion(state: state, context: context, hostName: host.name, pane: entryID))
        } else {
            ContentUnavailableView("Remote Version Unavailable", systemImage: "server.rack",
                                   description: Text("This project has no synced copy on that host."))
        }
    }

    private func load(_ host: ExecutionHostProfile, key: RemoteChangesState.RefreshKey?, force: Bool) async {
        state.pickedHost = host.id
        await state.refresh(sync, root: context.root, host: host, drafts: context.drafts, refreshKey: key, force: force)
    }

    private func header(_ host: ExecutionHostProfile) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Label("\(host.name) · Read Only", systemImage: "server.rack").lineLimit(1)
                Spacer(minLength: 8)
                if state.isRefreshing { ProgressView().controlSize(.small) }
                if isListed {
                    Button("Move Here") { Task { await state.moveHere([ref.path], context, pane: entryID) } }
                        .disabled(state.isApplying || !isCurrent)
                        .help("Bring \(host.name)’s changes into your local file")
                }
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await load(host, key: nil, force: true) } }
                    .labelStyle(.iconOnly)
                    .disabled(state.isRefreshing || state.isApplying)
                    .help("Check \(host.name) again")
            }
            .buttonStyle(.borderless)
            if isActive, let item = state.items[ref.path] {
                if let warning = item.warning { Text(warning).foregroundStyle(.orange) }
                if let caution = item.caution { Text(caution).foregroundStyle(.orange) }
                if mode == .hostChanges, let change = item.modeChange { Text(change) }
            }
            if isActive, let failure = state.failure { Text(failure).foregroundStyle(.orange) }
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func content(_ host: ExecutionHostProfile) -> some View {
        if isListed, let file = state.file(ref.path) {
            if mode == .hostChanges {
                if let item = state.items[ref.path] {
                    ChangeDiffDocument(change: item.change, content: diff)
                } else {
                    Text("Nothing new for your file here.")
                }
            } else if let data = file.after {
                let contents = String(decoding: data, as: UTF8.self)
                if mode == .hostPreview {
                    preview(contents)
                } else {
                    text(contents, shown)
                }
            } else {
                ContentUnavailableView("Deleted on \(host.name)", systemImage: "trash")
            }
        } else if let omission {
            ContentUnavailableView("Can’t Show This Version", systemImage: "eye.slash", description: Text("\(omission)."))
        } else if isActive, !state.isRefreshing, let problem = state.problem {
            ContentUnavailableView {
                Label("Can’t Get the File from \(host.name)", systemImage: "exclamationmark.triangle")
            } description: {
                Text(problem)
            } actions: {
                Button("Try Again") { Task { await load(host, key: nil, force: true) } }
            }
        } else if isSame {
            ContentUnavailableView {
                Label("No Remote Changes to Show", systemImage: "checkmark.circle")
            } description: {
                Text(openLocal == nil ? "This file isn’t among the changes on \(host.name). Open a terminal there to read it."
                     : "\(host.name) has nothing new for your local file.")
            } actions: {
                if let openLocal { Button("Open Local File", action: openLocal) }
            }
        } else if isCurrent, !isListed {
            ContentUnavailableView("Can’t Show This Version", systemImage: "eye.slash",
                                   description: Text("\(host.name) has too many changed files to list this one."))
        } else if loaded == request, !isActive, !state.isRefreshing {
            ContentUnavailableView {
                Label("Showing Another Host’s Files", systemImage: "server.rack")
            } actions: {
                Button("Show \(host.name)’s Version") { Task { await load(host, key: nil, force: true) } }
            }
        } else {
            ProgressView()
        }
    }
}

/// A file header's view modes, ending in Local and Remote while a host's version differs.
public struct FileVersionPicker: View {
    /// How the choices are laid out: the header's capsule, or items in its compact menu.
    public enum Style { case capsule, menu }

    @ObservedObject private var state: RemoteChangesState
    @ObservedObject private var sync: HostSync
    private let path: String
    private let root: URL
    private let chosenHost: UUID?
    private let modes: [FileViewMode]
    private let canPreview: Bool
    private let change: GitChange?
    private let style: Style
    @Binding private var selection: FileViewMode

    /// `modes` are those for the version here.
    public init(state: RemoteChangesState, sync: HostSync, path: String, root: URL, chosenHost: UUID?,
                modes: [FileViewMode], canPreview: Bool, change: GitChange?, style: Style = .capsule,
                selection: Binding<FileViewMode>) {
        self.state = state
        self.sync = sync
        self.path = path
        self.root = root
        self.chosenHost = chosenHost
        self.modes = modes
        self.canPreview = canPreview
        self.change = change
        self.style = style
        _selection = selection
    }

    public var body: some View {
        let hosts = sync.hostsWithSyncedFolder(root: root)
        let host = selection.isHostView
            ? hosts.first { $0.id == state.shownFiles[path]?.host }
            : state.differingHost(for: path, sync: sync, root: root, chosenHost: chosenHost)
        let shown = selection.isHostView ? FileViewMode.hostModes(canPreview: canPreview) : modes
        let showsHost = Binding(get: { selection.isHostView }, set: { show in
            guard show != selection.isHostView else { return }
            if show {
                guard let host else { return }
                state.showFile(path, on: host.id)
                let next = selection.onHost
                selection = next == .hostPreview && !canPreview ? .hostFile : next
            } else {
                selection = selection.onThisDevice(change: change)
            }
        })
        switch style {
        case .capsule:
            if host != nil || selection.isHostView {
                FileModePicker(modes: shown, selection: $selection, hostName: host?.name, showsHost: showsHost)
            } else if modes.count > 1 {
                FileModePicker(modes: modes, selection: $selection)
            }
        case .menu:
            FileModeMenuItems(modes: shown, selection: $selection)
            if host != nil || selection.isHostView {
                Button(selection.isHostView ? "Show Local Version" : "Show Remote Version",
                       systemImage: selection.isHostView ? "laptopcomputer" : "server.rack") {
                    showsHost.wrappedValue.toggle()
                }
            }
        }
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
    /// The views of a host's version.
    static func hostModes(canPreview: Bool) -> [FileViewMode] {
        [.hostFile, .hostChanges] + (canPreview ? [.hostPreview] : [])
    }
}
