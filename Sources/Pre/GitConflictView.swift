import AppKit
import EditorCore
import SwiftUI

@MainActor
final class ConflictNavigator: ObservableObject {
    @Published private(set) var regions: [GitConflictRegion] = []
    @Published private(set) var current: Int?
    weak var buffer: FileBuffer?

    func refresh() {
        regions = buffer.map { GitConflictMarkers($0.storage.string).regions } ?? []
        selectionChanged()
    }

    func selectionChanged() {
        guard let range = buffer?.textView?.selectedRange() else { current = nil; return }
        current = regions.firstIndex { NSLocationInRange(range.location, $0.range) }
    }

    func select(_ region: GitConflictRegion) {
        guard let buffer else { return }
        refresh()
        guard regions.contains(where: { $0.range == region.range }) else { return }
        reveal(region, in: buffer)
    }

    private func reveal(_ region: GitConflictRegion, in buffer: FileBuffer) {
        let position = buffer.lineIndex.lineAndColumn(at: region.range.location)
        buffer.goToLine(position.line, column: position.column, selectionLength: region.range.length, lineFraction: 0.2)
        selectionChanged()
    }

    func move(forward: Bool) {
        refresh()
        guard let buffer, !regions.isEmpty else { return }
        let offset = buffer.textView?.selectedRange().location ?? 0
        let next: Int
        if let current {
            next = (current + (forward ? 1 : regions.count - 1)) % regions.count
        } else if forward {
            next = regions.firstIndex { $0.range.location >= offset } ?? 0
        } else {
            next = regions.lastIndex { $0.range.location < offset } ?? regions.count - 1
        }
        reveal(regions[next], in: buffer)
    }
}

struct GitConflictView: View {
    @ObservedObject var model: WorkspaceWindowModel
    let change: GitChange
    @ObservedObject var buffer: FileBuffer
    /// True while the card opener owns the buffer's shared scroll view (see `MainArea`).
    var deferNativeEditor = false
    @StateObject private var list = ConflictNavigator()

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Menu("Take Entire File") {
                    wholeSide("Ours", deleted: change.index == "D")
                    wholeSide("Theirs", deleted: change.worktree == "D")
                }
                if !list.regions.isEmpty {
                    Button { list.move(forward: false) } label: { Image(systemName: "chevron.up") }
                        .accessibilityLabel("Previous Conflict")
                    if let index = list.current { Text("Conflict \(index + 1) of \(list.regions.count)") }
                    else { Text("\(list.regions.count) remaining") }
                    Button { list.move(forward: true) } label: { Image(systemName: "chevron.down") }
                        .accessibilityLabel("Next Conflict")
                }
                Spacer()
                Button("Mark Resolved") { model.stage([change]) }
            }
            if let error = model.gitActionError { Text(error).foregroundStyle(.red) }
            if !list.regions.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading) {
                            ForEach(Array(list.regions.enumerated()), id: \.offset) { index, region in
                                GroupBox {
                                    VStack(alignment: .leading) {
                                        side("Ours", region.oursLabel, region.ours)
                                        if let base = region.base { side("Base", region.baseLabel, base) }
                                        side("Theirs", region.theirsLabel, region.theirs)
                                        HStack {
                                            take("Ours", region.ours, region)
                                            take("Theirs", region.theirs, region)
                                            take("Both", region.ours + region.theirs, region)
                                        }
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                } label: {
                                    Button("Conflict \(index + 1)") { list.select(region) }
                                        .buttonStyle(.link)
                                }
                            }
                        }
                    }
                    .onChange(of: list.current) { _, index in
                        if let index { proxy.scrollTo(index, anchor: .top) }
                    }
                }
            }
            if deferNativeEditor {
                Color.clear
            } else if buffer.failure == nil {
                FileEditor(buffer: buffer, model: model)
            } else if let failure = buffer.failure { Text(failure) }
        }
        .padding(8)
        .onAppear {
            list.buffer = buffer
            buffer.conflictNavigator = list
            refresh()
        }
        .onDisappear {
            if buffer.conflictNavigator === list { buffer.conflictNavigator = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) { note in
            if let view = note.object as? NSTextView, view === buffer.textView { list.selectionChanged() }
        }
        .onReceive(buffer.charactersChanged.debounce(for: .milliseconds(150), scheduler: RunLoop.main)) { refresh() }
    }

    private func refresh() { list.refresh() }

    private func side(_ label: String, _ markerLabel: String, _ value: String) -> some View {
        VStack(alignment: .leading) {
            Text(markerLabel.isEmpty ? label : "\(label) (\(markerLabel))").font(.caption)
            Text(verbatim: value).font(.body.monospaced())
        }
    }

    private func take(_ name: String, _ value: String, _ region: GitConflictRegion) -> some View {
        Button("Take " + name) {
            guard GitConflictMarkers(buffer.storage.string).regions.contains(where: {
                $0.range == region.range && $0.ours == region.ours && $0.theirs == region.theirs && $0.base == region.base
            }) else { refresh(); return }
            let cursor = NSRange(location: region.range.location + (value as NSString).length, length: 0)
            buffer.applyEdit(TextEdit(range: region.range, replacement: value, selection: cursor), actionName: "Take " + name)
        }
    }

    private func wholeSide(_ name: String, deleted: Bool) -> some View {
        Button("Take " + name + (deleted ? " (Delete File)…" : "…")) {
            let alert = NSAlert()
            let choice: GitConflictChoice = name == "Ours" ? .ours : .theirs
            let prompt = GitPrompts.takeConflictSide(change, choice)
            alert.messageText = prompt.message
            alert.informativeText = prompt.information
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: prompt.confirmTitle)
            guard alert.runModal() == .alertSecondButtonReturn else { return }
            Task {
                if await model.runGitWrite({ try await $0.takeConflictSide(change, choice) }) != nil, !deleted {
                    buffer.reloadFromDisk(actionName: "Take " + name)
                    refresh()
                }
            }
        }
    }
}
