#if os(iOS)
import PreCore
import PreFiles
import SwiftUI

struct EditorView: View {
    @EnvironmentObject private var model: IPadModel

    var body: some View {
        if let url = model.selectedFile {
            content(url)
                .navigationTitle(url.lastPathComponent)
                .navigationBarTitleDisplayMode(.inline)
                .confirmationDialog("“\(url.lastPathComponent)” changed since you opened it.",
                                    isPresented: Binding(get: { model.conflict == url },
                                                         set: { if !$0 { model.conflict = nil } }),
                                    titleVisibility: .visible) {
                    Button("Replace with My Version", role: .destructive) { model.save(force: true) }
                    Button("Discard My Changes and Reload") { model.reload() }
                    Button("Cancel", role: .cancel) {}
                }
        } else {
            ContentUnavailableView("No File Selected", systemImage: "doc.text")
        }
    }

    @ViewBuilder
    private func content(_ url: URL) -> some View {
        switch model.fileState {
        case .none, .loading:
            ProgressView()
        case .unavailable(let message, let canDownload):
            ContentUnavailableView {
                Label("Can’t Open This File", systemImage: canDownload ? "icloud.slash" : "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                if canDownload {
                    Button("Download") { model.download() }.buttonStyle(.borderedProminent)
                }
                Button("Try Again") { model.retry() }
            }
        case .open:
            if let buffer = model.buffers[url] {
                if buffer.canWrite {
                    TextEditor(text: model.binding(for: url))
                        .font(.system(.body, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .toolbar {
                            ToolbarItem(placement: .primaryAction) {
                                Button("Save", systemImage: "square.and.arrow.down") { model.save() }
                                    .keyboardShortcut("s")
                                    .disabled(!buffer.isEdited)
                            }
                        }
                } else {
                    VStack(spacing: 0) {
                        Label("Read Only", systemImage: "lock")
                            .font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.vertical, 6)
                            .background(.bar)
                        ScrollView {
                            Text(buffer.text)
                                .font(.system(.body, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding()
                        }
                    }
                }
            }
        }
    }
}
#endif
