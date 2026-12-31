import Combine
import EditorCore
import SwiftUI

@MainActor public protocol CheckoutModel: ObservableObject where ObjectWillChangePublisher == ObservableObjectPublisher {
    var workspaces: ProjectWorkspaces<Self>? { get set }
    var checkoutRoot: URL? { get }
    var git: GitWorkspace? { get }
    /// Why Git can’t read this checkout, once a refresh has failed.
    var checkoutProblem: String? { get }
    var checkoutBusy: Bool { get }
    var checkoutHasEdits: Bool { get }
    var checkoutEntries: [SmartEntry] { get }
    func bindWorkspace(_ id: UUID)
    func openCheckoutEntry(_ entry: SmartEntry)
    func loadCheckout(_ url: URL, id: UUID) throws -> Self
    /// With `start`, a branch or commit, makes `branch` there and records a branch as its base.
    func addCheckout(_ url: URL, branch: String, start: String?) async throws
    func removeCheckout(_ url: URL) async throws
    /// Removes a checkout Git can’t read, and what’s left of it, without checking for changes.
    func discardCheckout(_ url: URL) async throws
    func offerHostRemoval(_ id: UUID, name: String, removed: URL) async
    func refreshCheckout()
    func closeCheckout()
}

/// One live model per checkout. The scene owns the group, even when its visible view is replaced.
@MainActor public final class ProjectWorkspaces<Model: CheckoutModel>: ObservableObject {
    struct Item: Codable, Identifiable {
        let id: UUID
        var name: String
    }
    struct Catalog: Codable {
        var items: [Item]
        var selected: UUID
    }
    public let main: Model
    @Published public private(set) var active: Model
    @Published private var catalog: Catalog
    @Published var error: String?
    /// A workspace that can’t be opened or deleted normally, and why. The person can discard it.
    @Published var unusable: (item: Item, reason: String)?
    @Published var working = false
    private var models: [UUID: Model] = [:]
    private var observations: [UUID: AnyCancellable] = [:]
    private var key: String?
    public var all: [Model] { models.isEmpty ? [main] : Array(models.values) }
    var items: [Item] { catalog.items }
    var selected: UUID { catalog.selected }
    var current: Item { items.first { $0.id == selected } ?? items[0] }

    public init(_ main: Model) {
        self.main = main
        active = main
        let first = Item(id: UUID(), name: "Main")
        catalog = Catalog(items: [first], selected: first.id)
        main.workspaces = self
    }

    private func path(_ id: UUID) -> URL {
        #if os(iOS)
        let base = URL.applicationSupportDirectory.appending(path: "Worktrees")
        #else
        let base = GitWorktree.defaultWorktreesDirectory(for: main.checkoutRoot!)
        #endif
        return base.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    public func restore(key: String) {
        guard self.key == nil, main.checkoutRoot != nil else { return }
        let storage = "projectWorkspaces." + key
        self.key = storage
        if let data = UserDefaults.standard.data(forKey: storage),
           let saved = try? JSONDecoder().decode(Catalog.self, from: data), !saved.items.isEmpty {
            catalog = saved
        }
        let first = items[0].id
        attach(main, first)
        for item in items.dropFirst() {
            do {
                try load(item.id)
            } catch { self.error = error.localizedDescription }
        }
        activate(models[selected] == nil ? first : selected)
    }

    private func load(_ id: UUID) throws {
        let url = path(id)
        guard FileManager.default.fileExists(atPath: url.appending(path: ".git").path) else {
            throw GitServiceError.refused("Missing checkout at \(url.path)")
        }
        attach(try main.loadCheckout(url, id: id), id)
    }

    private func attach(_ model: Model, _ id: UUID) {
        model.workspaces = self
        model.bindWorkspace(id)
        models[id] = model
        observations[id] = model.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    private func save() {
        if let key, let data = try? JSONEncoder().encode(catalog) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    func activate(_ id: UUID) {
        if models[id] == nil, key != nil, id != items[0].id {
            do { try load(id) } catch {
                if let item = items.first(where: { $0.id == id }) { unusable = (item, error.localizedDescription) }
                return
            }
        }
        guard let model = models[id] else { return }
        catalog.selected = id
        active = model
        save()
    }

    public func show(_ model: Model) {
        if let id = models.first(where: { $0.value === model })?.key { activate(id) }
    }

    public func activate(branch: String) -> Bool {
        guard let pair = models.first(where: { $0.value.git?.checkedOutBranch == branch }) else { return false }
        activate(pair.key)
        return true
    }

    /// Why `branch` can’t be deleted from `model`: another workspace has it open, so Git would refuse.
    public func deletionProblem(branch: String, from model: Model) -> String? {
        guard let item = items.first(where: { models[$0.id] !== model && self.branch($0.id) == branch }) else { return nil }
        return "“\(branch)” is open in the workspace “\(item.name)”. "
            + (item.id == items[0].id ? "Switch that workspace to another branch first." : "Delete that workspace or switch it to another branch first.")
    }

    public func canChangeBranch(_ model: Model) -> Bool {
        if model.checkoutHasEdits {
            error = "Save or discard unsaved files before switching branches."
            return false
        }
        if model.checkoutBusy || working {
            error = "Finish running work before switching branches, or open another workspace."
            return false
        }
        return true
    }

    /// The picker is the way out of a workspace, so it never depends on that checkout’s Git.
    public func showsPicker(for model: Model) -> Bool { items.count > 1 || model.git != nil }
    func activateMain() { activate(items[0].id) }

    func branch(_ id: UUID) -> String? { models[id]?.git?.checkedOutBranch }

    func rename(_ name: String) {
        guard let i = items.firstIndex(where: { $0.id == selected }), !name.isEmpty else { return }
        catalog.items[i].name = name
        save()
    }

    func create(branch: String, name: String) async {
        guard !working, let git = active.git else { return }
        guard !branch.isEmpty else { error = "Enter a branch name."; return }
        guard git.root.resolvingSymlinksInPath().path == active.checkoutRoot?.resolvingSymlinksInPath().path else {
            error = "Open the root of the Git repository to create workspaces."
            return
        }
        if activate(branch: branch) { return }
        working = true
        defer { working = false }
        let item = Item(id: UUID(), name: name.isEmpty ? branch : name)
        let url = path(item.id)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            // By name, so Git remembers the branch it came from.
            try await main.addCheckout(url, branch: branch, start: git.branches.contains(branch) ? nil : git.checkedOutBranch ?? git.status.oid)
            catalog.items.append(item)
            save()
            attach(try main.loadCheckout(url, id: item.id), item.id)
            activate(item.id)
            all.forEach { $0.refreshCheckout() }
        } catch { self.error = error.localizedDescription }
    }

    func delete(_ item: Item, discarding: Bool = false) async {
        let id = item.id, model = models[id]
        guard !working, id != items[0].id, items.contains(where: { $0.id == id }), discarding || model != nil else { return }
        guard model?.checkoutBusy != true, model?.checkoutHasEdits != true else {
            error = "Finish running work and save your edits before deleting this workspace."
            return
        }
        working = true
        defer { working = false }
        let url = path(id)
        do {
            if discarding { try await main.discardCheckout(url) } else { try await main.removeCheckout(url) }
            model?.closeCheckout()
            observations[id] = nil
            models[id] = nil
            catalog.items.removeAll { $0.id == id }
            if selected == id { activateMain() } else { save() }
            all.forEach { $0.refreshCheckout() }
            await main.offerHostRemoval(id, name: item.name, removed: url)
        } catch {
            // Git works in Main but not here, so a normal delete can never succeed.
            if !discarding, let model, model.git == nil, main.git != nil {
                unusable = (item, error.localizedDescription)
            } else { self.error = error.localizedDescription }
        }
    }

    private func otherEntries(for model: Model) -> [(UUID, SmartEntry)] {
        var seen = Set<String>()
        return items.flatMap { item -> [(UUID, SmartEntry)] in
            guard let other = models[item.id], other !== model else { return [] }
            return other.checkoutEntries.compactMap { entry in
                guard [.file, .folder, .chat, .terminal, .build].contains(entry.kind),
                      entry.id != SmartEntry.terminalLauncherID, entry.id != SmartEntry.chatLauncherID else { return nil }
                guard seen.insert("workspace/\(item.id)/\(entry.id)").inserted else { return nil }
                return (item.id, entry)
            }
        }
    }

    public func sharedEntries(for model: Model) -> [SmartEntry] {
        guard models.count > 1 else { return [] }
        return otherEntries(for: model).map { id, entry in
            let name = items.first { $0.id == id }?.name ?? ""
            var row = SmartEntry(id: "workspace/\(id)/\(entry.id)", kind: entry.kind,
                                 title: entry.title + " · " + name, detail: entry.detail, badge: entry.badge)
            row.isUnread = entry.isUnread
            row.chatProvider = entry.chatProvider
            return row
        }
    }

    @discardableResult public func route(_ id: String) -> Bool {
        route(id) { $0.openCheckoutEntry($1) }
    }

    /// Resolve a shared row before placement. Even a stale row must never enter a local layout.
    public func route(_ id: String, perform: (Model, SmartEntry) -> Void) -> Bool {
        guard id.hasPrefix("workspace/") else { return false }
        if let (owner, entry) = otherEntries(for: active).first(where: { "workspace/\($0.0)/\($0.1.id)" == id }) {
            activate(owner)
            perform(active, entry)
        }
        return true
    }
}

/// For menus that stay reachable with the sidebar hidden.
public struct ReturnToMainButton<Model: CheckoutModel>: View {
    @ObservedObject var group: ProjectWorkspaces<Model>
    public init(_ group: ProjectWorkspaces<Model>) { self.group = group }

    public var body: some View {
        if group.active !== group.main {
            Button("Return to Main Workspace", systemImage: "arrow.uturn.backward") { group.activateMain() }
        }
    }
}

private final class WorkspaceForm: ObservableObject {
    @Published var branch = ""
    @Published var name = ""
    @Published var creating = false
    @Published var renaming = false
    @Published var deleting = false
}

public struct WorkspacePicker<Model: CheckoutModel>: View {
    @ObservedObject var group: ProjectWorkspaces<Model>
    @StateObject private var form = WorkspaceForm()
    public init(_ group: ProjectWorkspaces<Model>) { self.group = group }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            menu
            if group.active !== group.main, group.active.git == nil, let problem = group.active.checkoutProblem {
                Text("Git can’t read this workspace: \(problem)")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Return to Main") { group.activateMain() }
                    .buttonStyle(.borderless)
            }
        }
    }

    private var discardWarning: String {
        #if os(iOS)
        "Pre can’t check this checkout for uncommitted changes. Deleting the workspace permanently deletes any files left in it. The branch is kept."
        #else
        "Pre can’t check this checkout for uncommitted changes. Deleting the workspace moves any files left in it to the Trash. The branch is kept."
        #endif
    }

    private var menu: some View {
        Menu {
            ForEach(group.items) { item in
                Button { group.activate(item.id) } label: {
                    let branch = group.branch(item.id)
                    let title = item.name + (branch == nil || branch == item.name ? "" : "  ·  " + (branch ?? ""))
                    if group.selected == item.id { Label(title, systemImage: "checkmark") }
                    else { Text(title) }
                }
            }
            Divider()
            Button("New Workspace…") {
                form.branch = ""
                form.name = ""
                form.creating = true
            }
            Button("Rename Workspace…") {
                form.name = group.current.name
                form.renaming = true
            }
            if group.active !== group.main {
                Button("Delete Workspace…", role: .destructive) { form.deleting = true }
            }
        } label: {
            #if os(iOS)
            // A list enlarges a Label’s icon, so match the entry rows’ icon size and column.
            HStack(spacing: 5) {
                Image(systemName: "rectangle.3.group").font(.system(size: 17)).frame(width: 24)
                Text(group.current.name)
            }
            .lineLimit(1).frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            #else
            Label(group.current.name, systemImage: "rectangle.3.group")
                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            #endif
        }
        .disabled(group.working)
        .alert("New Workspace", isPresented: $form.creating) {
            TextField("Branch", text: $form.branch)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
            TextField("Workspace name (optional)", text: $form.name)
            Button("Cancel", role: .cancel) {}
            Button("Open") {
                Task { await group.create(branch: form.branch.trimmingCharacters(in: .whitespacesAndNewlines),
                                          name: form.name.trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
        } message: { Text("Enter an existing branch or a new branch to create from the current commit.") }
        .alert("Rename Workspace", isPresented: $form.renaming) {
            TextField("Name", text: $form.name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { group.rename(form.name.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        .alert("Delete “\(group.current.name)”?", isPresented: $form.deleting) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { let item = group.current; Task { await group.delete(item) } }
        } message: { Text("Removes this checkout, including ignored files and local workspace history. The branch is kept.") }
        .alert("Can’t Use “\(group.unusable?.item.name ?? "")”",
               isPresented: Binding(get: { group.unusable != nil }, set: { if !$0 { group.unusable = nil } }),
               presenting: group.unusable) { unusable in
            Button("Cancel", role: .cancel) {}
            Button("Delete Anyway", role: .destructive) { Task { await group.delete(unusable.item, discarding: true) } }
        } message: { Text("\($0.reason)\n\n\(discardWarning)") }
        .alert("Workspaces", isPresented: Binding(get: { group.error != nil }, set: { if !$0 { group.error = nil } })) {
            Button("OK") { group.error = nil }
        } message: { Text(group.error ?? "") }
    }
}
