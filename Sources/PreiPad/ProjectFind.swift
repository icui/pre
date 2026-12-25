#if os(iOS)
import EditorCore
import PreWorkspaceUI
import SwiftUI

struct ProjectFind: View {
    @EnvironmentObject private var model: IPadModel
    let inPopup: Bool
    @State private var results: [SearchFileResult] = []
    @State private var displayed: Request?
    @State private var selected: String?
    @State private var status = ""
    @State private var include = ""
    @State private var exclude = ""

    private struct Request: Equatable {
        let query: SearchQuery
        let root: URL?
        let revision: Int
    }

    private var request: Request {
        Request(query: model.query, root: model.workspace?.root, revision: model.revision)
    }

    private func navigate(backwards: Bool) {
        guard let target = SearchTarget.adjacent(in: results, current: selected, backwards: backwards) else { return }
        reveal(target)
    }

    private enum MatchPlacement {
        case fromView
        case pane
        case split(MainAreaLayout.Edge)
    }

    private func reveal(_ target: SearchTarget, placement: MatchPlacement = .fromView) {
        let url = target.file.fileURL
        let entry = model.entry(for: url, isDirectory: false)
        selected = target.id
        model.previews.remove(url)
        model.searchTarget = (url, target.match)
        switch placement {
        case .fromView: model.openFromView(entry, inPopup: inPopup)
        case .pane: model.open(entry)
        case .split(let edge): model.open(entry, splitting: edge)
        }
    }

    private func preview(_ match: SearchMatch) -> Text {
        let text = match.previewText
        let range = NSRange(location: match.previewMatchStart, length: match.previewMatchLength)
        var snippet = AttributedString(text)
        if let indices = Range(range, in: text), let highlight = Range(indices, in: snippet) {
            snippet[highlight].backgroundColor = .yellow.opacity(0.35)
        }
        return Text(snippet)
    }

    var body: some View {
        VStack {
            HStack {
                TextField("Find in Files", text: $model.query.pattern)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .paneInputSurface()
                Menu("Options", systemImage: "slider.horizontal.3") {
                    Toggle("Match Case", isOn: $model.query.isCaseSensitive)
                    Toggle("Whole Words", isOn: $model.query.isWholeWord)
                    Toggle("Regular Expression", isOn: $model.query.isRegex)
                    Toggle("Symbols Only", isOn: $model.query.symbolsOnly)
                    Toggle("Respect .gitignore", isOn: $model.query.respectGitignore)
                    Picker("Scope", selection: $model.query.contentScope) {
                        ForEach(SearchContentScope.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                }.labelStyle(.iconOnly)
            }
            DisclosureGroup("File Filters") {
                TextField("Include, e.g. *.swift", text: $include)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .paneInputSurface()
                    .onChange(of: include) { model.query.includeGlobs = SearchQuery.parseGlobs(include) }
                TextField("Exclude, e.g. Tests/**", text: $exclude)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .paneInputSurface()
                    .onChange(of: exclude) { model.query.excludeGlobs = SearchQuery.parseGlobs(exclude) }
            }
            HStack {
                Text(status).font(.caption).foregroundStyle(.paneSecondary)
                Spacer()
                Button("Previous Match", systemImage: "chevron.up") { navigate(backwards: true) }
                Button("Next Match", systemImage: "chevron.down") { navigate(backwards: false) }
            }
            .labelStyle(.iconOnly)
            .disabled(results.isEmpty)
            List(results) { file in
                Section {
                    ForEach(file.matches) { match in
                        let target = SearchTarget(file: file, match: match)
                        Button {
                            reveal(target)
                        } label: {
                            HStack {
                                Text(String(match.line)).foregroundStyle(.paneSecondary)
                                preview(match).lineLimit(2)
                            }.font(.system(.callout, design: .monospaced))
                        }
                        .foregroundStyle(.primary)
                        .compactContextMenu(wholeRow: true) {
                            ContextMenuItem.button("Open", systemImage: "arrow.up.forward.square") { reveal(target, placement: .fromView) }
                            ContextMenuItem.button("Open in Pane", systemImage: "rectangle.inset.filled") { reveal(target, placement: .pane) }
                            ContextMenuItem.divider
                            ContextMenuItem.openInSplit { edge in reveal(target, placement: .split(edge)) }
                            ContextMenuItem.divider
                            ContextMenuItem.button(
                                EditorCommand.openContainingFolder.descriptor.title,
                                systemImage: "folder",
                                disabled: !model.canOpenContainingFolder(file.fileURL)
                            ) {
                                model.openContainingFolder(file.fileURL)
                            }
                        }
                        .listRowBackground(Color.clear)
                    }
                } header: {
                    Text(file.relativePath)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .compactContextMenu(highlight: .rounded) {
                            if let first = file.matches.first {
                                let target = SearchTarget(file: file, match: first)
                                ContextMenuItem.button("Open First Match", systemImage: "arrow.up.forward.square") {
                                    reveal(target, placement: .fromView)
                                }
                                ContextMenuItem.button("Open in Pane", systemImage: "rectangle.inset.filled") {
                                    reveal(target, placement: .pane)
                                }
                                ContextMenuItem.button("Open in Background", systemImage: "sidebar.leading") {
                                    model.openInBackground([model.entry(for: file.fileURL, isDirectory: false)])
                                }
                                ContextMenuItem.divider
                                ContextMenuItem.openInSplit(edges: [.right, .bottom]) { edge in
                                    reveal(target, placement: .split(edge))
                                }
                                ContextMenuItem.divider
                            }
                            ContextMenuItem.button(
                                EditorCommand.openContainingFolder.descriptor.title,
                                systemImage: "folder",
                                disabled: !model.canOpenContainingFolder(file.fileURL)
                            ) {
                                model.openContainingFolder(file.fileURL)
                            }
                        }
                }
                .listRowBackground(Color.clear)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        .padding()
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .onAppear {
            include = model.query.includeGlobs.joined(separator: ", ")
            exclude = model.query.excludeGlobs.joined(separator: ", ")
        }
        .task(id: request) { [request] in
            let refreshing = displayed?.root == request.root && displayed?.query == request.query
            if !refreshing {
                selected = nil
                results = []
                status = ""
            }
            displayed = request
            guard let root = request.root, !request.query.pattern.isEmpty else { return }
            status = "Searching…"
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            let drafts = model.buffers.filter { $0.value.isEdited }.mapValues(\.text)
            let stream = WorkspaceSearchEngine.search(query: request.query,
                roots: [SearchRoot(url: root, isMainFolder: true)], openFileOverrides: drafts, gitExecutable: nil)
            var pending: [SearchFileResult] = []
            for await event in stream {
                guard !Task.isCancelled, request == self.request else { return }
                switch event {
                case .fileMatched(let file):
                    if refreshing { pending.append(file) }
                    else { results.append(file) }
                case .progress(let count): status = "Searched \(count) files…"
                case .finished(let summary):
                    if refreshing {
                        (results, selected) = SearchTarget.refreshed(pending, replacing: results, selected: selected)
                    }
                    status = summary.statusLabel
                case .failed(let error): status = error.message
                }
            }
        }
    }
}
#endif
