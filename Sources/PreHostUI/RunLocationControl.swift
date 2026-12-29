import PreWorkspaceUI
import SwiftUI

/// The title bar button naming where this workspace's tasks, terminals and new chats run. A dot marks sync
/// paused on any of its hosts, and a spinner files being sent. It doesn't say whether the host is reachable:
/// no connection is held per workspace.
public struct RunLocationControl<Choices: View>: View {
    @ObservedObject var sync: HostSync
    let root: URL
    let name: String?
    let isLocal: Bool
    let isWorktree: Bool
    let problem: String?
    let showsName: Bool
    let choices: Choices

    /// `name` is nil until a host is chosen on a device that can't run work itself.
    public init(sync: HostSync, root: URL, name: String?, isLocal: Bool = false, isWorktree: Bool = false, problem: String? = nil,
                showsName: Bool, @ViewBuilder choices: () -> Choices) {
        self.sync = sync
        self.root = root
        self.name = name
        self.isLocal = isLocal
        self.isWorktree = isWorktree
        self.problem = problem
        self.showsName = showsName
        self.choices = choices()
    }

    public var body: some View {
        let notice = sync.toolbarNotice(root: root)
        Menu {
            choices
        } label: {
            HStack(spacing: 4) {
                if !sync.activity.isEmpty {
                    ProgressView().controlSize(.mini).allowsHitTesting(false)
                } else {
                    Image(systemName: problem != nil ? "exclamationmark.triangle" : isLocal ? "desktopcomputer" : isWorktree ? "arrow.triangle.branch" : "server.rack")
                        .font(.titlebarSymbol(11, weight: .medium))
                        .overlay(alignment: .topTrailing) {
                            if notice != nil { Circle().fill(.orange).frame(width: 6, height: 6).offset(x: 3, y: -3) }
                        }
                }
                if showsName {
                    Text(name ?? "Choose Host")
                        .font(.titlebarText())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: isWorktree ? 200 : 120, alignment: .leading)
                }
            }
            .foregroundStyle(tint)
        }
        .titlebarMenu(hasText: true)
        .help((problem ?? name.map { "Tasks, terminals and new chats run on \($0)." } ?? "Choose where tasks, terminals and new chats run.")
              + (notice.map { " " + $0 } ?? ""))
        .accessibilityLabel(name.map { "Run On \($0)" } ?? "Run On, Choose Host")
        .accessibilityValue(notice ?? "")
        .accessibilityIdentifier("PreRunLocationButton")
    }

    private var tint: AnyShapeStyle {
        if problem != nil { return AnyShapeStyle(.orange) }
        #if os(macOS)
        // A host stands out from This Mac. `.primary` keeps the button style's own color.
        return isLocal ? AnyShapeStyle(.primary) : AnyShapeStyle(Color.accentColor)
        #else
        return AnyShapeStyle(.primary)
        #endif
    }
}
