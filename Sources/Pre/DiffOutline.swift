import AppKit
import EditorCore
import PreWorkspaceUI
import SwiftUI

enum DiffOutlineTarget: Hashable {
    case top
    case bottom
    case segment(SplitDiffSegmentID)
    case rawHunk(Int)
    case runFile(String)
}

struct DiffOutlineItem: Identifiable, Equatable {
    enum Kind: Equatable {
        case file(path: String, statusLabel: String?, badgeLabel: String?, added: Int, removed: Int)
        case hunk(index: Int, lineLabel: String, context: String, added: Int, removed: Int)
    }

    let id: String
    let kind: Kind
    let target: DiffOutlineTarget
    var isCurrent: Bool = false

    var searchableText: String {
        switch kind {
        case let .file(path, statusLabel, badgeLabel, _, _):
            return [path, statusLabel, badgeLabel].compactMap { $0 }.joined(separator: " ")
        case let .hunk(_, lineLabel, context, _, _):
            return context.isEmpty ? lineLabel : "\(lineLabel) \(context)"
        }
    }

    var addedCount: Int {
        switch kind {
        case let .file(_, _, _, added, _), let .hunk(_, _, _, added, _): added
        }
    }

    var removedCount: Int {
        switch kind {
        case let .file(_, _, _, _, removed), let .hunk(_, _, _, _, removed): removed
        }
    }
}

struct DiffOutlineSection: Identifiable, Equatable {
    let id: String
    let title: String
    let items: [DiffOutlineItem]
}

/// Bridges a diff/commit view's parsed files or hunks to the pane/popup header bar's Outline button.
@MainActor
final class DiffOutlineController: ObservableObject {
    @Published private(set) var sections: [DiffOutlineSection] = []
    @Published private(set) var headerTitle: String = "Outline"
    @Published private(set) var filterPlaceholder: String = "Filter…"
    @Published private(set) var totalAdded: Int = 0
    @Published private(set) var totalRemoved: Int = 0
    @Published private(set) var primaryUnitSingular: String = "item"
    @Published private(set) var primaryUnitPlural: String = "items"
    @Published private(set) var primaryCount: Int = 0
    @Published private(set) var scrollRequest: Int = 0
    private(set) var pendingTarget: DiffOutlineTarget?
    var onShowFind: ((String?) -> Void)?

    var totalItemCount: Int { sections.reduce(0) { $0 + $1.items.count } }
    var isEmpty: Bool { totalItemCount == 0 }

    func jump(to target: DiffOutlineTarget) {
        pendingTarget = target
        scrollRequest &+= 1
    }

    func update(from document: SplitDiffDocument, prefersFileOutline: Bool) {
        if document.files.count > 1 || (prefersFileOutline && !document.files.isEmpty) {
            let fileItems = document.files.map { file -> DiffOutlineItem in
                let path = file.displayPath ?? "File \(file.id + 1)"
                let target: DiffOutlineTarget = if file.displayPath != nil || document.files.count > 1 {
                    .segment(.fileHeader(file.id))
                } else if let firstHunk = file.hunks.first {
                    .segment(.hunkHeader(file: file.id, hunk: firstHunk.id))
                } else {
                    .top
                }
                return DiffOutlineItem(
                    id: "file-\(file.id)",
                    kind: .file(
                        path: path,
                        statusLabel: file.statusLabel,
                        badgeLabel: file.isBinary ? "Binary" : nil,
                        added: file.addedCount,
                        removed: file.removedCount
                    ),
                    target: target
                )
            }
            var built = [DiffOutlineSection(id: "files", title: "Changed Files", items: fileItems)]
            if document.files.count == 1, let only = document.files.first, only.hunks.count > 1 {
                built.append(DiffOutlineSection(
                    id: "hunks",
                    title: "Hunks",
                    items: Self.hunkItems(from: only.hunks, fileID: only.id)
                ))
            }
            sections = built
            headerTitle = "Changed Files"
            filterPlaceholder = "Filter files…"
            primaryUnitSingular = "file"
            primaryUnitPlural = "files"
            primaryCount = fileItems.count
            totalAdded = fileItems.reduce(0) { $0 + $1.addedCount }
            totalRemoved = fileItems.reduce(0) { $0 + $1.removedCount }
        } else if let file = document.files.first, !file.hunks.isEmpty {
            let items = Self.hunkItems(from: file.hunks, fileID: file.id)
            sections = [DiffOutlineSection(id: "hunks", title: "Hunks", items: items)]
            headerTitle = "Hunks"
            filterPlaceholder = "Filter hunks…"
            primaryUnitSingular = "hunk"
            primaryUnitPlural = "hunks"
            primaryCount = items.count
            totalAdded = items.reduce(0) { $0 + $1.addedCount }
            totalRemoved = items.reduce(0) { $0 + $1.removedCount }
        } else {
            clear()
        }
    }

    func update(fromHunks splitHunks: [SplitDiffDocument.Hunk], rawCount: Int) {
        if !splitHunks.isEmpty {
            let items = Self.hunkItems(from: splitHunks, fileID: 0)
            sections = [DiffOutlineSection(id: "hunks", title: "Hunks", items: items)]
            headerTitle = "Hunks"
            filterPlaceholder = "Filter hunks…"
            primaryUnitSingular = "hunk"
            primaryUnitPlural = "hunks"
            primaryCount = items.count
            totalAdded = items.reduce(0) { $0 + $1.addedCount }
            totalRemoved = items.reduce(0) { $0 + $1.removedCount }
        } else if rawCount > 0 {
            let items = (0..<rawCount).map { index in
                DiffOutlineItem(
                    id: "raw-hunk-\(index)",
                    kind: .hunk(index: index + 1, lineLabel: "Hunk \(index + 1)", context: "", added: 0, removed: 0),
                    target: .rawHunk(index)
                )
            }
            sections = [DiffOutlineSection(id: "hunks", title: "Hunks", items: items)]
            headerTitle = "Hunks"
            filterPlaceholder = "Filter hunks…"
            primaryUnitSingular = "hunk"
            primaryUnitPlural = "hunks"
            primaryCount = items.count
            totalAdded = 0
            totalRemoved = 0
        } else {
            clear()
        }
    }

    func update(from review: RunReview?, currentPath: String) {
        guard let review else {
            clear()
            return
        }
        var built: [DiffOutlineSection] = []
        if review.changes.count > 1 {
            let fileItems = review.changes.map { change -> DiffOutlineItem in
                let status: String? = switch change.kind {
                case .created: "New file"
                case .deleted: "Deleted"
                case .modified: nil
                }
                return DiffOutlineItem(
                    id: "run-file-\(change.path)",
                    kind: .file(
                        path: change.path,
                        statusLabel: status,
                        badgeLabel: change.hasDiff ? nil : "Diff unavailable",
                        added: change.added,
                        removed: change.removed
                    ),
                    target: .runFile(change.path),
                    isCurrent: change.path == currentPath
                )
            }
            built.append(DiffOutlineSection(id: "files", title: "Changed Files", items: fileItems))
        }
        if let current = review.changes.first(where: { $0.path == currentPath }),
           (review.changes.count == 1 ? !current.hunks.isEmpty : current.hunks.count > 1) {
            let hunkItems = current.hunks.enumerated().map { index, hunk -> DiffOutlineItem in
                let firstLine = hunk.text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
                    .first.map(String.init) ?? ""
                let fragmentLen = GitPatchColors.fragmentLength(firstLine)
                let summary = SplitDiffDocument.Hunk.parseOutlineSummary(header: firstLine, fragmentLength: fragmentLen)
                let added = hunk.lines.count { $0.kind == .added }
                let removed = hunk.lines.count { $0.kind == .removed }
                return DiffOutlineItem(
                    id: "run-hunk-\(index)",
                    kind: .hunk(
                        index: index + 1,
                        lineLabel: summary.lineLabel.isEmpty ? "Line \(hunk.focusLine)" : summary.lineLabel,
                        context: summary.context,
                        added: added,
                        removed: removed
                    ),
                    target: .segment(.hunkHeader(file: 0, hunk: index))
                )
            }
            built.append(DiffOutlineSection(id: "hunks", title: "Hunks", items: hunkItems))
        }
        guard !built.isEmpty else {
            clear()
            return
        }
        sections = built
        if review.changes.count > 1 {
            headerTitle = "Changed Files"
            filterPlaceholder = "Filter files…"
            primaryUnitSingular = "file"
            primaryUnitPlural = "files"
            primaryCount = review.changes.count
            totalAdded = review.changes.reduce(0) { $0 + $1.added }
            totalRemoved = review.changes.reduce(0) { $0 + $1.removed }
        } else {
            let hunks = built[0].items
            headerTitle = "Hunks"
            filterPlaceholder = "Filter hunks…"
            primaryUnitSingular = "hunk"
            primaryUnitPlural = "hunks"
            primaryCount = hunks.count
            totalAdded = hunks.reduce(0) { $0 + $1.addedCount }
            totalRemoved = hunks.reduce(0) { $0 + $1.removedCount }
        }
    }

    private func clear() {
        sections = []
        primaryCount = 0
        totalAdded = 0
        totalRemoved = 0
    }

    private static func hunkItems(from hunks: [SplitDiffDocument.Hunk], fileID: Int) -> [DiffOutlineItem] {
        hunks.enumerated().map { index, hunk in
            let summary = hunk.outlineSummary
            return DiffOutlineItem(
                id: "hunk-\(fileID)-\(index)",
                kind: .hunk(
                    index: index + 1,
                    lineLabel: summary.lineLabel,
                    context: summary.context,
                    added: hunk.addedCount,
                    removed: hunk.removedCount
                ),
                target: .segment(.hunkHeader(file: fileID, hunk: index))
            )
        }
    }
}

private struct DiffOutlineRegistrationModifier: ViewModifier {
    @ObservedObject var window: WorkspaceWindowModel
    let entryID: SmartEntry.ID
    let controller: DiffOutlineController
    @Environment(\.isInsidePopup) private var isInsidePopup
    @Environment(\.isCardOpenerClone) private var isCardOpenerClone

    private var key: PaneFindRegistrationKey {
        PaneFindRegistrationKey(entryID: entryID, isPopup: isInsidePopup)
    }

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard !isCardOpenerClone else { return }
                window.registerDiffOutlineController(controller, for: key)
            }
            .onDisappear {
                guard !isCardOpenerClone else { return }
                window.unregisterDiffOutlineController(controller, for: key)
            }
    }
}

extension View {
    func registerDiffOutline(_ controller: DiffOutlineController, entryID: SmartEntry.ID, in window: WorkspaceWindowModel) -> some View {
        modifier(DiffOutlineRegistrationModifier(window: window, entryID: entryID, controller: controller))
    }
}

/// Header toolbar button opening `DiffOutlinePopover` to jump between changed files or hunks.
struct DiffOutlineButton: View {
    let controller: DiffOutlineController?

    var body: some View {
        if let controller {
            DiffOutlineActiveButton(controller: controller)
        } else {
            Button {} label: {
                Image(systemName: "list.bullet")
            }
            .buttonStyle(FlatToolbarButtonStyle())
            .disabled(true)
            .fixedSize()
            .accessibilityLabel("Outline")
            .accessibilityIdentifier("PreDiffOutlineButton")
            .help("Outline")
        }
    }
}

private struct DiffOutlineActiveButton: View {
    @ObservedObject var controller: DiffOutlineController

    @MainActor
    private final class PopoverState: ObservableObject {
        @Published var isPresented = false
    }

    @StateObject private var popover = PopoverState()

    var body: some View {
        Button {
            popover.isPresented.toggle()
        } label: {
            Image(systemName: "list.bullet")
        }
        .buttonStyle(FlatToolbarButtonStyle(isSelected: popover.isPresented))
        .disabled(controller.isEmpty)
        .fixedSize()
        .accessibilityLabel("Outline")
        .accessibilityIdentifier("PreDiffOutlineButton")
        .help(helpText)
        .popover(isPresented: $popover.isPresented, arrowEdge: .bottom) {
            DiffOutlinePopover(controller: controller) {
                popover.isPresented = false
            }
        }
    }

    private var helpText: String {
        guard !controller.isEmpty else { return "Outline" }
        let unit = controller.primaryCount == 1 ? controller.primaryUnitSingular : controller.primaryUnitPlural
        return "Outline · \(controller.primaryCount) \(unit)"
    }
}

@MainActor
private final class DiffOutlinePopoverState: ObservableObject {
    @Published var query = ""
}

private struct DiffOutlinePopover: View {
    @ObservedObject var controller: DiffOutlineController
    let dismiss: () -> Void
    @StateObject private var state = DiffOutlinePopoverState()

    var body: some View {
        let trimmedQuery = state.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filteredSections: [DiffOutlineSection] = if trimmedQuery.isEmpty {
            controller.sections
        } else {
            controller.sections.compactMap { section in
                let matched = section.items.filter { $0.searchableText.localizedCaseInsensitiveContains(trimmedQuery) }
                return matched.isEmpty ? nil : DiffOutlineSection(id: section.id, title: section.title, items: matched)
            }
        }
        let filteredCount = filteredSections.reduce(0) { $0 + $1.items.count }
        let showSectionHeaders = filteredSections.count > 1

        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                if filteredSections.isEmpty {
                    VStack(spacing: 8) {
                        Text("No matching \(controller.primaryUnitPlural)")
                            .font(.callout)
                            .foregroundStyle(.paneSecondary)
                        if !trimmedQuery.isEmpty, let onShowFind = controller.onShowFind {
                            Button("Find “\(trimmedQuery)” in diff") {
                                dismiss()
                                onShowFind(trimmedQuery)
                            }
                            .buttonStyle(.link)
                            .font(.callout)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                } else {
                    ForEach(Array(filteredSections.enumerated()), id: \.element.id) { sectionIndex, section in
                        if sectionIndex > 0 {
                            Divider()
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                        }
                        if showSectionHeaders {
                            Text(section.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.paneSecondary)
                                .padding(.horizontal, 8)
                                .padding(.top, 2)
                                .padding(.bottom, 3)
                        }
                        ForEach(section.items) { item in
                            DiffOutlineRow(item: item) {
                                controller.jump(to: item.target)
                                dismiss()
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.bottom, 6)
        }
        .contentMargins(.top, 6, for: .scrollContent)
        .scrollEdgeEffectStyle(.soft, for: .vertical)
        .safeAreaBar(edge: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(controller.headerTitle)
                        .font(.headline)
                    Spacer()
                    if trimmedQuery.isEmpty {
                        HStack(spacing: 6) {
                            let unit = controller.primaryCount == 1
                                ? controller.primaryUnitSingular
                                : controller.primaryUnitPlural
                            Text("\(controller.primaryCount) \(unit)")
                                .font(.caption)
                                .foregroundStyle(.paneSecondary)
                                .monospacedDigit()
                            let total = GitLineStat(added: controller.totalAdded, removed: controller.totalRemoved)
                            if total.isNonZero {
                                GitLineStatLabel(stat: total)
                            }
                        }
                    } else {
                        Text("\(filteredCount) of \(controller.totalItemCount)")
                            .font(.caption)
                            .foregroundStyle(.paneSecondary)
                            .monospacedDigit()
                    }
                }
                if controller.totalItemCount >= 5 {
                    TextField(controller.filterPlaceholder, text: $state.query)
                        .paneTextField()
                        .onSubmit {
                            if let first = filteredSections.first?.items.first {
                                controller.jump(to: first.target)
                                dismiss()
                            } else if !trimmedQuery.isEmpty, let onShowFind = controller.onShowFind {
                                dismiss()
                                onShowFind(trimmedQuery)
                            }
                        }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 8)
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            HStack(spacing: 4) {
                ChatOutlineFooterButton(title: "Top", symbol: "arrow.up.to.line", helpText: "Jump to top") {
                    controller.jump(to: .top)
                    dismiss()
                }
                ChatOutlineFooterButton(title: "Bottom", symbol: "arrow.down.to.line", helpText: "Jump to bottom") {
                    controller.jump(to: .bottom)
                    dismiss()
                }
                Spacer()
                if let onShowFind = controller.onShowFind {
                    ChatOutlineFooterButton(
                        title: "Find",
                        symbol: "magnifyingglass",
                        helpText: trimmedQuery.isEmpty ? "Find in Diff (⌘F)" : "Find “\(trimmedQuery)” in Diff"
                    ) {
                        dismiss()
                        onShowFind(trimmedQuery.isEmpty ? nil : trimmedQuery)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
        }
        .frame(width: 340)
        .frame(maxHeight: 440)
    }
}

private struct DiffOutlineRow: View {
    let item: DiffOutlineItem
    let action: () -> Void
    @StateObject private var hover = HoverState()

    var body: some View {
        Button(action: action) {
            switch item.kind {
            case let .file(path, statusLabel, badgeLabel, added, removed):
                fileRow(path: path, statusLabel: statusLabel, badgeLabel: badgeLabel, added: added, removed: removed)
            case let .hunk(index, lineLabel, context, added, removed):
                hunkRow(index: index, lineLabel: lineLabel, context: context, added: added, removed: removed)
            }
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovering = $0 }
    }

    private func fileRow(path: String, statusLabel: String?, badgeLabel: String?, added: Int, removed: Int) -> some View {
        let (name, directory) = Self.splitPath(path)
        let stat = GitLineStat(added: added, removed: removed)
        return HStack(alignment: .center, spacing: 8) {
            Image(systemName: "doc.text")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(statusColor(statusLabel) ?? (item.isCurrent ? Color.accentColor : .paneSecondary))
                .frame(width: 16, alignment: .center)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(name)
                        .font(.callout.weight(item.isCurrent ? .semibold : .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let statusLabel {
                        Text(statusLabel)
                            .font(.caption2)
                            .foregroundStyle(statusColor(statusLabel) ?? .paneSecondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color(nsColor: .quaternaryLabelColor).opacity(0.25)))
                    }
                    if let badgeLabel {
                        Text(badgeLabel)
                            .font(.caption2)
                            .foregroundStyle(.paneSecondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color(nsColor: .quaternaryLabelColor).opacity(0.25)))
                    }
                }
                if let directory {
                    Text(directory)
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 4)
            if stat.isNonZero {
                GitLineStatLabel(stat: stat)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background {
            RoundedRectangle(cornerRadius: 6)
                .fill(hover.isHovering ? AnyShapeStyle(.fill.tertiary)
                      : item.isCurrent ? AnyShapeStyle(.fill.quaternary)
                      : AnyShapeStyle(.clear))
        }
        .contentShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityLabel(path)
    }

    private func hunkRow(index: Int, lineLabel: String, context: String, added: Int, removed: Int) -> some View {
        let stat = GitLineStat(added: added, removed: removed)
        return HStack(alignment: .top, spacing: 8) {
            Text("\(index)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.paneTertiary)
                .frame(width: 18, alignment: .trailing)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(lineLabel)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if !context.isEmpty {
                    Text(context)
                        .font(.caption.monospaced())
                        .foregroundStyle(.paneSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 4)
            if stat.isNonZero {
                GitLineStatLabel(stat: stat)
                    .padding(.top, 2)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background {
            RoundedRectangle(cornerRadius: 6)
                .fill(hover.isHovering ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear))
        }
        .contentShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityLabel(context.isEmpty ? lineLabel : "\(lineLabel), \(context)")
    }

    private func statusColor(_ statusLabel: String?) -> Color? {
        switch statusLabel {
        case "New file": GitColors.added
        case "Deleted": GitColors.removed
        case "Renamed": GitColors.renamed
        default: nil
        }
    }

    private static func splitPath(_ path: String) -> (name: String, directory: String?) {
        // Rename paths look like "old/a.swift → new/b.swift"; keep them intact as a single label.
        if path.contains(" → ") { return (path, nil) }
        guard let slash = path.lastIndex(of: "/") else { return (path, nil) }
        let dir = String(path[..<slash])
        let name = String(path[path.index(after: slash)...])
        return (name.isEmpty ? path : name, dir.isEmpty ? nil : dir)
    }
}
