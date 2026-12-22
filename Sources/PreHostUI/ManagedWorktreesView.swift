import PreCore
import PreHostClient
import SwiftUI
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Where a list of managed worktrees comes from: this Mac's own, or a host over its connection.
@MainActor
public protocol ManagedWorktreeSource: AnyObject {
    /// "This Mac" or the host's name.
    var place: String { get }
    var isRemote: Bool { get }
    func list() async throws -> [ManagedWorktreeStatus]
    func keep(_ id: String, _ keep: Bool) async throws
    func remove(_ id: String, discardingChanges: Bool) async throws
    /// Returns the new path.
    func promote(_ id: String, branch: String, base: CommitID?) async throws -> String
}

/// One project's managed worktrees on a host. Each request opens its own connection and closes it,
/// so a list left on screen doesn't keep the host's server busy.
@MainActor
public final class HostWorktreeSource: ManagedWorktreeSource {
    private let host: ExecutionHostProfile
    private let backend: any HostBackend
    private let project: () throws -> Identity<Workspace>

    public init(host: ExecutionHostProfile, backend: any HostBackend, project: @escaping () throws -> Identity<Workspace>) {
        self.host = host
        self.backend = backend
        self.project = project
    }

    public var place: String { host.name }
    public var isRemote: Bool { true }

    private func connected<T>(_ body: (HostConnection) async throws -> T) async throws -> T {
        let connection = try await backend.open(host, workspace: project()) { _ in }
        defer { connection.close() }
        return try await body(connection)
    }

    public func list() async throws -> [ManagedWorktreeStatus] { try await connected { try await $0.worktrees() } }

    public func keep(_ id: String, _ keep: Bool) async throws {
        try await connected { _ = try await $0.call(.keepWorktree(worktree: id, keep: keep)) }
    }

    public func remove(_ id: String, discardingChanges: Bool) async throws {
        try await connected { _ = try await $0.call(.removeWorktree(worktree: id, discardingChanges: discardingChanges)) }
    }

    public func promote(_ id: String, branch: String, base: CommitID?) async throws -> String {
        try await connected { try await $0.promote(id, branch: branch, base: base) }
    }
}

/// The state behind one list: loading, the actions, and what they ask before going ahead.
@MainActor
public final class ManagedWorktreesModel: ObservableObject {
    @Published public private(set) var worktrees: [ManagedWorktreeStatus]?
    @Published public private(set) var isWorking = false
    @Published public var problem: String?
    @Published public private(set) var notice: String?
    @Published var removing: ManagedWorktreeStatus?
    @Published var promoting: ManagedWorktreeStatus?
    @Published var branch = ""
    public let source: any ManagedWorktreeSource
    private let onChange: () -> Void
    private var reloads = 0

    public init(source: any ManagedWorktreeSource, onChange: @escaping () -> Void = {}) {
        self.source = source
        self.onChange = onChange
    }

    public func reload() {
        reloads += 1
        let reload = reloads
        isWorking = true
        Task {
            do {
                let list = try await source.list()
                guard reload == reloads else { return }
                // A promotion's own refresh keeps its notice; a later change to the list drops it.
                if let known = worktrees, known.map(\.id) != list.map(\.id) { notice = nil }
                worktrees = list
                problem = nil
            } catch {
                guard reload == reloads else { return }
                problem = error.localizedDescription
            }
            isWorking = false
        }
    }

    public func setKept(_ worktree: ManagedWorktreeStatus, _ keep: Bool) {
        perform { try await self.source.keep(worktree.id, keep) }
    }

    func confirmRemoval(_ worktree: ManagedWorktreeStatus) {
        perform {
            // The dialog said it's open elsewhere, so removing it also releases it.
            if worktree.openedOutside { try await self.source.keep(worktree.id, false) }
            // Only what the dialog described may be deleted: a copy that was clean then and has
            // changes now is refused.
            try await self.source.remove(worktree.id, discardingChanges: !worktree.isDisposable)
        }
    }

    func beginPromotion(_ worktree: ManagedWorktreeStatus) {
        branch = ""
        promoting = worktree
    }

    func confirmPromotion(_ worktree: ManagedWorktreeStatus) {
        let branch = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !branch.isEmpty else { return }
        perform {
            if worktree.openedOutside { try await self.source.keep(worktree.id, false) }
            let path = try await self.source.promote(worktree.id, branch: branch, base: worktree.head)
            self.notice = "\(worktree.id) is now an ordinary worktree on “\(branch)”: \(path)"
        }
    }

    private func perform(_ action: @escaping () async throws -> Void) {
        isWorking = true
        notice = nil
        problem = nil
        Task {
            var failure: String?
            do { try await action() } catch { failure = error.localizedDescription }
            onChange()
            if let list = try? await source.list() { worktrees = list }
            problem = failure
            isWorking = false
        }
    }

    static func copy(_ text: String) {
        #if canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #elseif canImport(UIKit)
        UIPasteboard.general.string = text
        #endif
    }
}

/// The rows of one list, with their menus and confirmations. `extra` adds actions only the
/// machine holding the files can offer, such as opening a window or Finder.
public struct ManagedWorktreesList<Extra: View>: View {
    @ObservedObject var model: ManagedWorktreesModel
    let extra: (ManagedWorktreeStatus) -> Extra

    public init(model: ManagedWorktreesModel, @ViewBuilder extra: @escaping (ManagedWorktreeStatus) -> Extra) {
        self.model = model
        self.extra = extra
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(model.source.place).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                if model.isWorking { ProgressView().controlSize(.mini) }
                Spacer(minLength: 0)
                Button(model.worktrees == nil ? "Show" : "Refresh") { model.reload() }
                    .controlSize(.small)
                    .disabled(model.isWorking)
                    .accessibilityLabel("\(model.worktrees == nil ? "Show" : "Refresh") worktrees on \(model.source.place)")
            }
            if let worktrees = model.worktrees {
                if worktrees.isEmpty {
                    Text("None").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(worktrees) { row($0) }
            }
            if let notice = model.notice {
                Text(notice).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .alert("Remove worktree \(model.removing?.id ?? "")?", isPresented: isSet(\.removing), presenting: model.removing) { worktree in
            Button(worktree.isDisposable ? "Remove" : "Remove Anyway", role: .destructive) { model.confirmRemoval(worktree) }
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
        } message: { worktree in
            Text(removalMessage(worktree))
        }
        .alert("Keep as Regular Worktree", isPresented: isSet(\.promoting), presenting: model.promoting) { worktree in
            TextField("New branch name", text: $model.branch)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
            Button("Keep") { model.confirmPromotion(worktree) }
            Button("Cancel", role: .cancel) {}
        } message: { worktree in
            Text(promotionMessage(worktree))
        }
    }

    private func row(_ worktree: ManagedWorktreeStatus) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(worktree.label).font(.callout.weight(.medium)).lineLimit(1)
                    Text(worktree.id.prefix(8)).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                Text(worktree.summary).font(.caption)
                    .foregroundStyle(worktree.problem == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                Text(worktree.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            .help(details(worktree))
            Spacer(minLength: 8)
            Menu { actions(worktree) } label: { Image(systemName: "ellipsis.circle") }
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(model.isWorking)
                .accessibilityLabel("Actions for worktree \(worktree.id)")
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .contextMenu { actions(worktree) }
    }

    @ViewBuilder private func actions(_ worktree: ManagedWorktreeStatus) -> some View {
        extra(worktree)
        Button(model.source.isRemote ? "Copy Remote Path" : "Copy Path") { ManagedWorktreesModel.copy(worktree.path) }
        if worktree.problem == nil {
            Divider()
            if !worktree.kept { Button("Keep") { model.setKept(worktree, true) } }
            if worktree.kept || worktree.openedOutside { Button("Release") { model.setKept(worktree, false) } }
            Button("Keep as Regular Worktree…") { model.beginPromotion(worktree) }.disabled(worktree.inUse)
            Divider()
            Button("Remove…", role: .destructive) { model.removing = worktree }.disabled(worktree.inUse)
        }
    }

    private func isSet(_ key: ReferenceWritableKeyPath<ManagedWorktreesModel, ManagedWorktreeStatus?>) -> Binding<Bool> {
        Binding(get: { model[keyPath: key] != nil }, set: { if !$0 { model[keyPath: key] = nil } })
    }

    private func details(_ worktree: ManagedWorktreeStatus) -> String {
        ([worktree.path] + worktree.uses.suffix(8).map { use in
            "\(use.label): \(use.ended != nil ? "ended" : worktree.inUse ? "running" : "interrupted") (run \(use.run))"
        }).joined(separator: "\n")
    }

    private func removalMessage(_ worktree: ManagedWorktreeStatus) -> String {
        var text = worktree.isDisposable ? "It has no changes." : "\(worktree.summary). Everything in it is deleted."
        if worktree.openedOutside { text += " It was opened in another app; close it there first." }
        return text + " \(worktree.path)"
    }

    private func promotionMessage(_ worktree: ManagedWorktreeStatus) -> String {
        var text = "Moves it out of Pre’s managed folder and puts it on a new branch"
        if let head = worktree.head {
            text += " from \(head.value.prefix(9))" + (worktree.headSubject.map { " “\($0)”" } ?? "")
        }
        text += ". Its changes stay uncommitted, and Pre stops cleaning it up."
        if worktree.openedOutside { text += " It was opened in another app; close it there first." }
        return text
    }
}

public extension ManagedWorktreesList where Extra == EmptyView {
    init(model: ManagedWorktreesModel) { self.init(model: model) { _ in EmptyView() } }
}
