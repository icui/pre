#if os(iOS)
import EditorCore
import PreWorkspaceUI
import SwiftUI

/// The files one reply changed in the synced copy on its host, below the message it ended with.
struct IPadRunReviewCard: View {
    @EnvironmentObject private var model: IPadModel
    let review: RunReview
    let session: ChatSession
    @State private var shown: RunFileChange?

    var body: some View {
        let hostName = session.place?.host.displayName ?? "the host"
        let count = review.changes.count + (review.skipped ?? 0)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label(review.changesUnavailable ? "Changes unavailable" : "Changed \(count) \(count == 1 ? "file" : "files")",
                      systemImage: review.changesUnavailable ? "exclamationmark.triangle"
                        : review.isReviewed ? "checkmark.circle" : "plus.forwardslash.minus")
                    .font(.callout.weight(.medium))
                Text(review.isReviewed ? "on \(hostName) · Reviewed" : "on \(hostName)")
                    .font(.caption).foregroundStyle(.paneSecondary)
            }
            .lineLimit(1)
            ForEach(review.changes) { change in
                Button { shown = change } label: { row(change) }.buttonStyle(.plain)
            }
            if review.changesUnavailable {
                Text("Pre couldn’t get this turn’s changes from \(hostName). Retrieve Changes shows what’s in the synced copy.")
                    .font(.caption).foregroundStyle(.paneSecondary)
            } else if let skipped = review.skipped {
                Text("\(skipped) changed \(skipped == 1 ? "file isn’t" : "files aren’t") shown: binary, large or private.")
                    .font(.caption).foregroundStyle(.paneSecondary)
            }
            HStack(spacing: 8) {
                if model.chatHost(session) != nil {
                    Button("Retrieve Changes…") { model.retrieveChanges(of: session) }
                }
                if !review.isReviewed {
                    Button("Mark as Reviewed") { model.markReviewed(review.id, in: session.id) }
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .sheet(item: $shown) { IPadRunDiff(changes: review.changes, path: $0.path) }
    }

    private func row(_ change: RunFileChange) -> some View {
        HStack(spacing: 6) {
            GitStatusLabel(code: "." + change.kind.code, compact: true)
            Text(change.path).lineLimit(1).truncationMode(.middle)
            if !change.isReported {
                Text("observed during this run").font(.caption).foregroundStyle(.paneSecondary)
            }
            Spacer(minLength: 8)
            if change.hasDiff {
                Text("+\(change.added)").foregroundStyle(.green)
                Text("−\(change.removed)").foregroundStyle(.red)
            }
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .font(.callout)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

/// One changed file's diff, with arrows to the reply's other files.
private struct IPadRunDiff: View {
    @EnvironmentObject private var model: IPadModel
    @Environment(\.dismiss) private var dismiss
    let changes: [RunFileChange]
    @State var path: String
    @State private var document: SplitDiffDocument?

    var body: some View {
        let index = changes.firstIndex { $0.path == path } ?? 0
        let change = changes[index]
        NavigationStack {
            Group {
                if change.hunks.isEmpty {
                    ContentUnavailableView("No Changes to Show", systemImage: "plusminus",
                                           description: Text("No textual differences."))
                } else if let document {
                    DiffDocumentView(document: document, prefersSplit: model.settings.string(for: .editorDiffLayout) != "unified")
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(change.path)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if changes.count > 1 {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        Button("Previous Changed File", systemImage: "chevron.left") { path = changes[index - 1].path }
                            .disabled(index == 0)
                        Button("Next Changed File", systemImage: "chevron.right") { path = changes[index + 1].path }
                            .disabled(index == changes.count - 1)
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task(id: path) {
                document = nil
                let hunks = change.hunks
                let parsed = await Task.detached {
                    SplitDiffDocument.parse(hunks.map(\.text).joined(separator: "\n"), insideFile: true)
                }.value
                if !Task.isCancelled { document = parsed }
            }
        }
        .presentationSizing(.page)
    }
}
#endif
