import EditorCore
import PreCore
import PreHostClient
import PreWorkspaceUI
import SwiftUI

/// Every worktree this project has on its hosts, with the space each takes.
struct HostWorktreesSheet: View {
    @ObservedObject var sync: HostBranchSync
    @ObservedObject var management: HostWorktreeManagement
    @Environment(\.dismiss) private var dismiss

    private var isBusy: Bool { management.sections.contains { sync.activity[$0.id] != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Host Worktrees").font(.headline)
                Spacer()
                if management.isLoading || isBusy { ProgressView().controlSize(.small) }
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await sync.load(management) } }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(management.isLoading || isBusy)
            }
            .padding(20)
            Divider()
            if management.sections.isEmpty {
                ContentUnavailableView("No Host Worktrees", systemImage: "server.rack", description: Text("A branch gets one on a host when you first run something there."))
            } else {
                List { ForEach(management.sections) { section($0) } }
                    .listStyle(.inset)
                    .scrollContentBackground(.hidden)
            }
            Divider()
            footer.padding(20)
        }
        #if os(macOS)
        .frame(width: 620, height: 480)
        #else
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PaneColors.canvasBackground)
        #endif
        .task { await sync.load(management) }
        .modifier(HostBranchQuestions(sync: sync, isActive: true))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("PreHostWorktreesSheet")
    }

    private func section(_ section: HostWorktreeManagement.Section) -> some View {
        Section {
            if let problem = section.problem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if let folder = section.folder {
                HostFolderRow(label: "Project folder", folder: folder,
                              message: "New worktrees go here, from all your devices. Existing ones stay where they are.") { chosen in
                    Task { await sync.changeFolder(chosen, management, on: section.host) }
                }
                .disabled(management.isLoading || isBusy)
            }
            if let entries = section.entries {
                if entries.isEmpty { Text("No worktrees").foregroundStyle(.secondary) }
                ForEach(entries) { row($0, section) }
            } else if section.problem == nil { Text("Checking…").foregroundStyle(.secondary) }
        } header: {
            HStack {
                Text(section.host.name)
                Spacer()
                if let step = sync.activity[section.id] {
                    Text(step)
                } else if section.isMeasured, let summary = sync.worktreeSummary(root: management.context.root, host: section.id) { Text(summary) }
            }
        }
    }

    private func row(_ entry: HostWorktreeEntry, _ section: HostWorktreeManagement.Section) -> some View {
        let status = entry.status
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(status.branch).lineLimit(1).truncationMode(.middle)
                    if entry.isActive { Text("Checked out here").font(.caption).foregroundStyle(.secondary) }
                }
                if !entry.states.isEmpty {
                    Text(entry.states.map(\.rawValue).joined(separator: " · ")).font(.caption).foregroundStyle(.orange)
                }
                if let problem = status.problem { Text(problem).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                if let used = status.lastUsed {
                    Text("Last used \(used.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                if let size = status.size { Text(HostWorktreeManagement.bytes(size)).monospacedDigit() }
                if let ignored = status.ignoredSize, ignored > 0 {
                    Text("\(HostWorktreeManagement.bytes(ignored)) ignored").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            Menu {
                if status.problem == nil {
                    Button("Clean Ignored Files…") { act(section.host) { await sync.clean(status.branch, management.context, on: section.host) } }
                }
                Button("Delete Worktree…", role: .destructive) { act(section.host) { await sync.delete(status.branch, management.context, on: section.host) } }
            } label: { Image(systemName: "ellipsis.circle") }
                #if os(macOS)
                .menuStyle(.borderlessButton)
                #endif
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(status.inUse || status.isCommitting || isBusy)
                .accessibilityLabel("Actions for \(status.branch)")
        }
        .help(status.path)
    }

    private func act(_ host: ExecutionHostProfile, _ body: @escaping () async -> Void) {
        Task {
            await body()
            await sync.load(management)
        }
    }

    private var footer: some View {
        let inactive = management.inactive, unused = management.unused, isReady = management.isMeasured && !management.isLoading && !isBusy
        return ViewThatFits(in: .horizontal) {
            HStack {
                bulk(inactive, unused, isReady)
                Spacer()
                done
            }
            VStack(alignment: .leading, spacing: 10) {
                bulk(inactive, unused, isReady)
                done
            }
        }
    }

    private var done: some View { Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }

    @ViewBuilder private func bulk(_ inactive: [HostWorktreeManagement.Item], _ unused: [HostWorktreeManagement.Item], _ isReady: Bool) -> some View {
        Button("Clean Inactive Build Caches\(size(inactive) { $0.ignoredSize })…") { Task { await sync.cleanInactive(management) } }
            .disabled(!isReady || inactive.isEmpty)
            .help("Delete ignored files in worktrees that aren’t checked out here or in use")
        Button("Delete Clean Unused Worktrees\(size(unused) { $0.size })…") { Task { await sync.deleteUnused(management) } }
            .disabled(!isReady || unused.isEmpty)
            .help("Delete worktrees without uncommitted or unpulled work, whose branch is merged or gone here")
    }

    private func size(_ items: [HostWorktreeManagement.Item], _ bytes: (BranchWorktreeStatus) -> Int64?) -> String {
        items.isEmpty ? "" : " (\(HostWorktreeManagement.bytes(items.reduce(0) { $0 + (bytes($1.entry.status) ?? 0) })))"
    }
}
