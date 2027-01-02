import Combine
import EditorCore
import SwiftUI

@MainActor public protocol CheckoutModel: ObservableObject where ObjectWillChangePublisher == ObservableObjectPublisher {
    var workspaces: ProjectWorkspaces<Self>? { get set }
    var checkoutRoot: URL? { get }
    var git: GitWorkspace? { get }
    var gitService: (any GitService)? { get }
    var configuredDefaultBranch: String? { get }
    /// Why Git can’t read this checkout, once a refresh has failed.
    var checkoutProblem: String? { get }
    var checkoutBusy: Bool { get }
    var checkoutHasEdits: Bool { get }
    var checkoutEntries: [SmartEntry] { get }
    var terminalHistory: [TerminalHistory] { get }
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
    /// Takes over what belongs to the window, such as a hidden sidebar, when this workspace replaces `previous` in it.
    func adoptWindow(from previous: Self)
    /// The switch to this workspace has finished moving.
    func windowSettled()
}

/// One live model per checkout. The scene owns the group, even when its visible view is replaced.
@MainActor public final class ProjectWorkspaces<Model: CheckoutModel>: ObservableObject {
    struct Item: Codable, Identifiable {
        let id: UUID
        var name: String
        /// Nil until chosen: Pre picks one by the workspace’s place in the list.
        var symbol: String?
        var color: WorkspaceColor?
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
    /// What `WorkspaceDialogs` shows: the workspace being created or edited, and the one to confirm deleting.
    @Published var editing: WorkspaceDraft?
    @Published var deleting: UUID?
    let switcher = WorkspaceSwitcher()
    /// Workspaces whose panes stay built while hidden, so going back to one only shows them. iPad only. One not
    /// visited yet isn't built ahead: its panes would contact hosts or start other work on their own.
    @Published private(set) var layers: [Model]
    /// Whose toolbar the window has. Building one takes several frames, so it follows once a switch has finished moving.
    @Published public private(set) var toolbarOwner: Model
    private var layerUse: [ObjectIdentifier] = []
    private static var layerLimit: Int { 4 }
    private var models: [UUID: Model] = [:]
    private var observations: [UUID: AnyCancellable] = [:]
    private var key: String?
    public var all: [Model] { models.isEmpty ? [main] : Array(models.values) }
    /// `model` has read Git again. When its branch moved, workspaces based on that branch compare with it again.
    public func gitChanged(in model: Model, from old: GitWorkspace?) {
        guard let old, let new = model.git, let branch = new.checkedOutBranch, old.root == new.root,
              old.checkedOutBranch == branch, old.status.oid != new.status.oid else { return }
        for other in all where other !== model && other.git?.baseRelation?.base == branch { other.refreshCheckout() }
    }
    var items: [Item] { catalog.items }
    var selected: UUID { catalog.selected }
    var current: Item { items.first { $0.id == selected } ?? items[0] }

    public init(_ main: Model) {
        self.main = main
        active = main
        layers = [main]
        toolbarOwner = main
        let first = Item(id: UUID(), name: "Main")
        catalog = Catalog(items: [first], selected: first.id)
        main.workspaces = self
        _ = switcher.select(first.id, animated: false)
        switcher.settled = { [weak self] in
            guard let self else { return }
            if toolbarOwner !== active { toolbarOwner = active }
            active.windowSettled()
            // Another workspace can have moved this one's base, even with no workspace on it.
            active.refreshCheckout()
        }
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
        activate(models[selected] == nil ? first : selected, animated: false)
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

    /// False when the checkout can’t be opened, after offering to discard it.
    func loadIfNeeded(_ id: UUID) -> Bool {
        guard models[id] == nil, key != nil, id != items[0].id else { return true }
        do { try load(id) } catch {
            if let item = items.first(where: { $0.id == id }) { unusable = (item, error.localizedDescription) }
            return false
        }
        return true
    }

    func activate(_ id: UUID, animated: Bool = true) {
        guard loadIfNeeded(id), let model = models[id] else { return }
        // First, so the pills are already moving while the views below change.
        let isSettled = switcher.select(id, animated: animated)
        catalog.selected = id
        if active !== model {
            model.adoptWindow(from: active)
            active = model
            keepLayer(model)
        }
        if isSettled { switcher.settled() }
        save()
    }

    private func keepLayer(_ model: Model) {
        let id = ObjectIdentifier(model)
        layerUse.removeAll { $0 == id }
        layerUse.append(id)
        guard !layers.contains(where: { $0 === model }) else { return }
        layers.append(model)
        guard layers.count > Self.layerLimit,
              let oldest = layers.filter({ $0 !== model })
                .min(by: { (layerUse.firstIndex(of: ObjectIdentifier($0)) ?? -1) < (layerUse.firstIndex(of: ObjectIdentifier($1)) ?? -1) })
        else { return }
        layers.removeAll { $0 === oldest }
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

    public var canCreate: Bool { !working && canBranch(from: current) }
    /// Asks for a workspace that starts where the current one is.
    public func newWorkspace() {
        if canCreate { editing = draft(from: current) }
    }

    func canBranch(from item: Item) -> Bool { models[item.id]?.git != nil }

    func id(of model: Model) -> UUID? { models.first { $0.value === model }?.key }

    /// The branch too, when the name doesn’t already say it.
    func title(_ item: Item) -> String {
        let branch = branch(item.id)
        return item.name + (branch == nil || branch == item.name ? "" : "  ·  " + (branch ?? ""))
    }

    func symbol(_ item: Item) -> String {
        guard let index = items.firstIndex(where: { $0.id == item.id }), item.symbol == nil else { return item.symbol ?? WorkspaceIcon.main }
        return index == 0 ? WorkspaceIcon.main : WorkspaceIcon.all[(index - 1) % WorkspaceIcon.all.count]
    }

    func color(_ item: Item) -> WorkspaceColor {
        let index = items.firstIndex { $0.id == item.id } ?? 0
        return item.color ?? WorkspaceColor.allCases[index % WorkspaceColor.allCases.count]
    }

    func isUnread(_ id: UUID) -> Bool { models[id]?.checkoutEntries.contains(where: \.isUnread) ?? false }

    func draft(editing item: Item) -> WorkspaceDraft {
        let model = models[item.id]
        return WorkspaceDraft(id: item.id, name: item.name, symbol: symbol(item), color: color(item),
                              git: model?.git, configuredDefault: model?.configuredDefaultBranch)
    }

    /// A new workspace, whose new branch starts where `source` is.
    func draft(from source: Item) -> WorkspaceDraft {
        let symbols = items.map(symbol), colors = items.map(color)
        return WorkspaceDraft(id: nil, name: "",
                              symbol: WorkspaceIcon.all.first { !symbols.contains($0) } ?? WorkspaceIcon.all[0],
                              color: WorkspaceColor.allCases.first { !colors.contains($0) } ?? .blue,
                              source: (source.id, branch(source.id) ?? source.name))
    }

    func save(_ draft: WorkspaceDraft) async {
        guard let id = draft.id else {
            guard let source = draft.source?.id else { return }
            return await create(branch: draft.trimmedBranch, from: source, name: draft.trimmedName, symbol: draft.symbol, color: draft.color)
        }
        guard !draft.trimmedName.isEmpty else { return }
        if let branch = draft.editingBranch, draft.base != draft.originalBase {
            guard let model = models[id], let git = model.git, git.checkedOutBranch == branch,
                  let service = model.gitService, draft.base.map(git.branches.contains) ?? true else {
                error = "The available branches changed. Open Edit Workspace again to choose a base."
                return
            }
            do {
                try await service.setBranchBase(draft.base, for: branch)
                model.refreshCheckout()
            } catch {
                self.error = error.localizedDescription
                return
            }
        }
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        catalog.items[i].name = draft.trimmedName
        catalog.items[i].symbol = draft.symbol
        catalog.items[i].color = draft.color
        save()
    }

    func create(branch: String, from source: UUID, name: String, symbol: String, color: WorkspaceColor) async {
        guard !working, let model = models[source], let git = model.git else { return }
        guard !branch.isEmpty else { error = "Enter a branch name."; return }
        guard git.root.resolvingSymlinksInPath().path == model.checkoutRoot?.resolvingSymlinksInPath().path else {
            error = "Open the root of the Git repository to create workspaces."
            return
        }
        if activate(branch: branch) { return }
        working = true
        defer { working = false }
        let item = Item(id: UUID(), name: name.isEmpty ? branch : name, symbol: symbol, color: color)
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
            layers.removeAll { $0 === model }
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

    /// `own` and the other workspaces' entries, with past terminals newest-closed first across the project,
    /// so the sidebar limit keeps the newest.
    public func projectEntries(_ own: [SmartEntry], for model: Model) -> [SmartEntry] {
        let shared = sharedEntries(for: model)
        guard !shared.isEmpty else { return own }
        var closed: [SmartEntry.ID: Date] = [:]
        for record in model.terminalHistory { closed[record.id] = record.closed }
        for (id, other) in models where other !== model {
            for record in other.terminalHistory { closed["workspace/\(id)/\(record.id)"] = record.closed }
        }
        return TerminalHistory.newestClosedFirst(own + shared, closed: closed)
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

/// Every workspace by name, and the commands for them. For menus that stay reachable with the sidebar hidden.
public struct WorkspacesMenu<Model: CheckoutModel>: View {
    @ObservedObject var group: ProjectWorkspaces<Model>
    let newShortcut: KeyboardShortcut?

    /// `newShortcut` is for a menu bar, where the item answers to it.
    public init(_ group: ProjectWorkspaces<Model>, newShortcut: KeyboardShortcut? = nil) {
        self.group = group
        self.newShortcut = newShortcut
    }

    public var body: some View {
        if group.showsPicker(for: group.active) {
            Menu("Workspaces", systemImage: "square.stack") {
                Section {
                    ForEach(group.items) { item in
                        Toggle(isOn: Binding(get: { group.selected == item.id }, set: { _ in group.activate(item.id) })) {
                            Label(group.title(item), systemImage: group.symbol(item))
                        }
                    }
                }
                WorkspaceCommands(group: group, item: group.current, newShortcut: newShortcut)
            }
            .disabled(group.working)
        }
    }
}

/// New, starting from `item`, and what can be done with it.
struct WorkspaceCommands<Model: CheckoutModel>: View {
    @ObservedObject var group: ProjectWorkspaces<Model>
    let item: ProjectWorkspaces<Model>.Item
    var newShortcut: KeyboardShortcut?

    var body: some View {
        Button("New Workspace…", systemImage: "plus") { group.editing = group.draft(from: item) }
            .keyboardShortcut(newShortcut)
            .disabled(!group.canBranch(from: item))
        Button("Edit Workspace…", systemImage: "pencil") { group.editing = group.draft(editing: item) }
        if item.id != group.items.first?.id {
            Button("Delete Workspace…", systemImage: "trash", role: .destructive) {
                if group.loadIfNeeded(item.id) { group.deleting = item.id }
            }
        }
    }
}

/// The sidebar’s workspaces: a quiet menu for one, a strip to switch between several.
public struct WorkspacePicker<Model: CheckoutModel>: View {
    @ObservedObject var group: ProjectWorkspaces<Model>
    public init(_ group: ProjectWorkspaces<Model>) { self.group = group }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if group.items.count > 1 {
                WorkspaceStrip(group: group, switcher: group.switcher)
            } else {
                singleMenu
            }
            if group.active !== group.main, group.active.git == nil, let problem = group.active.checkoutProblem {
                Text("Git can’t read this workspace: \(problem)")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Return to Main") { group.activateMain() }
                    .buttonStyle(.borderless)
            }
        }
        // Without the sidebar’s vibrancy, which would add its background to the colors.
        .environment(\.backgroundMaterial, nil)
    }

    private var singleMenu: some View {
        Menu { WorkspaceCommands(group: group, item: group.current) } label: {
            #if os(iOS)
            // Match the entry rows’ icon size and column.
            HStack(spacing: 5) {
                Image(systemName: group.symbol(group.current)).symbolVariant(.fill)
                    .font(.system(size: 17)).frame(width: 24)
                    .foregroundStyle(group.color(group.current).color)
                Text(group.current.name)
            }
            .lineLimit(1).frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            #else
            Label(group.current.name, systemImage: group.symbol(group.current))
                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            #endif
        }
        .disabled(group.working)
    }
}

/// The sheets and alerts for the group’s workspaces. They belong to the window, since menus open them with the sidebar hidden.
public struct WorkspaceDialogs<Model: CheckoutModel>: View {
    @ObservedObject var group: ProjectWorkspaces<Model>
    public init(_ group: ProjectWorkspaces<Model>) { self.group = group }

    private var deleting: ProjectWorkspaces<Model>.Item? { group.items.first { $0.id == group.deleting } }

    private var discardWarning: String {
        #if os(iOS)
        "Pre can’t check this checkout for uncommitted changes. Deleting the workspace permanently deletes any files left in it. The branch is kept."
        #else
        "Pre can’t check this checkout for uncommitted changes. Deleting the workspace moves any files left in it to the Trash. The branch is kept."
        #endif
    }

    public var body: some View {
        Color.clear
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .sheet(item: $group.editing) { draft in
            WorkspaceEditor(draft: draft) { Task { await group.save(draft) } }
        }
        .alert("Delete “\(deleting?.name ?? "")”?",
               isPresented: Binding(get: { deleting != nil }, set: { if !$0 { group.deleting = nil } }),
               presenting: deleting) { item in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { Task { await group.delete(item) } }
        } message: { _ in Text("Removes this checkout, including ignored files and local workspace history. The branch is kept.") }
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
