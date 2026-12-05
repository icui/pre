import AppKit
import EditorCore
import SwiftUI

private final class ConflictList: ObservableObject {
    @Published var regions: [GitConflictRegion] = []
}

struct GitConflictView: View {
    @ObservedObject var model: WorkspaceWindowModel
    let change: GitChange
    @ObservedObject var buffer: FileBuffer
    @StateObject private var list = ConflictList()

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Menu("Take Entire File") {
                    wholeSide("Ours", deleted: change.index == "D")
                    wholeSide("Theirs", deleted: change.worktree == "D")
                }
                Spacer()
                Button("Mark Resolved") { model.stage([change]) }
            }
            if let error = model.gitActionError { Text(error).foregroundStyle(.red) }
            if !list.regions.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading) {
                        ForEach(Array(list.regions.enumerated()), id: \.offset) { index, region in
                            GroupBox("Conflict \(index + 1)") {
                                VStack(alignment: .leading) {
                                    side("Ours", region.ours)
                                    if let base = region.base { side("Base", base) }
                                    side("Theirs", region.theirs)
                                    HStack {
                                        take("Ours", region.ours, region)
                                        take("Theirs", region.theirs, region)
                                        take("Both", region.ours + region.theirs, region)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
            }
            if buffer.failure == nil {
                FileEditor(buffer: buffer, model: model)
            } else if let failure = buffer.failure { Text(failure) }
        }
        .padding(8)
        .onAppear { refresh() }
        .onReceive(buffer.charactersChanged.debounce(for: .milliseconds(150), scheduler: RunLoop.main)) { refresh() }
    }

    private func refresh() { list.regions = GitConflictMarkers(buffer.storage.string).regions }

    private func side(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading) {
            Text(label).font(.caption)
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
            alert.messageText = deleted ? "Resolve by deleting this file?" : "Replace the working file with " + name + "?"
            alert.informativeText = change.path
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Take " + name)
            guard alert.runModal() == .alertSecondButtonReturn else { return }
            Task {
                let args = deleted ? ["rm", "--"] : ["checkout", "--" + name.lowercased(), "--"]
                if await model.runGitAction(args + [change.path]), !deleted { buffer.diskChanged(); buffer.useDiskVersion(); refresh() }
            }
        }
    }
}
