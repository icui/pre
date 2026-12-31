import EditorCore
import PreCore
import PreWorkspaceUI
import SwiftUI

public struct ChangeOpenMenu: View {
    let open: (LinkPlacement) -> Void
    public init(open: @escaping (LinkPlacement) -> Void) { self.open = open }

    public var body: some View {
        Button("Open as Popup") { open(.popup) }
        Button("Open in Pane") { open(.pane) }
        Button("Open to the Right") { open(.split(.right)) }
    }
}

public struct ChangeDiffDocument<Content: View>: View {
    let change: RunFileChange
    let content: (SplitDiffDocument) -> Content
    @State private var document: SplitDiffDocument?

    public init(change: RunFileChange, @ViewBuilder content: @escaping (SplitDiffDocument) -> Content) {
        self.change = change
        self.content = content
    }

    public var body: some View {
        VStack(spacing: 0) {
            if change.hunks.isEmpty {
                ContentUnavailableView("No Changes to Show", systemImage: "plusminus",
                                       description: Text("No textual differences."))
            } else if let document {
                content(document)
            } else {
                ProgressView()
            }
        }
        .task(id: change.hunks) {
            document = nil
            let hunks = change.hunks
            let parsed = await Task.detached {
                SplitDiffDocument.parse(hunks.map(\.text).joined(separator: "\n"), insideFile: true)
            }.value
            if !Task.isCancelled { document = parsed }
        }
    }
}

/// Files hooks added to a commit that nobody chose.
struct HookAdditionsNote: View {
    let additions: HookAdditions
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("A hook added \(additions.count == 1 ? "a file" : "\(additions.count) files") you didn’t choose to the last commit:", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
            Text(additions.files.prefix(10).joined(separator: "\n") + (additions.count > 10 ? "\n…and \(additions.count - 10) more" : "")).textSelection(.enabled)
            Text(detail).font(.caption).foregroundStyle(.paneSecondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("PreWorktreeHookAdditions")
    }
}

/// What Git or a hook on a host printed when it stopped a commit.
struct CommitOutput: View {
    let text: String

    var body: some View {
        ScrollView {
            Text(text).font(.caption.monospaced()).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(6)
        }
        .frame(maxHeight: 160)
        .fixedSize(horizontal: false, vertical: true)
        .paneInputSurface()
        .accessibilityIdentifier("PreWorktreeCommitOutput")
    }
}

/// Why the last commit on a host wasn't made, with what Git or a hook printed.
struct CommitFailureNote: View {
    let failure: String
    let output: String?
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(failure).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Dismiss", action: dismiss).buttonStyle(.borderless)
            }
            if let output { CommitOutput(text: output) }
        }
        .font(.caption)
    }
}

/// What's being done on a host, under its commit box.
struct HostCommitProgress: View {
    let text: String
    /// Stops a commit being made, while there is one.
    let cancel: (() -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text(text)
            Spacer(minLength: 8)
            if let cancel {
                Button("Cancel Commit", action: cancel)
                    .buttonStyle(.borderless)
                    .help("Stop the commit and the hook it’s running")
                    .accessibilityIdentifier("PreHostCancelCommit")
            }
        }
    }
}

extension WorktreeChanges.Omission.Reason {
    var label: String {
        switch self {
        case .path: "Private or unsupported path"
        case .link: "Link or submodule"
        case .lfs: "Git LFS pointer"
        case .binary: "Not UTF-8 text"
        case .tooLarge: "Larger than 1 MB"
        case .overLimit: "Too many large files to read at once"
        }
    }
}
