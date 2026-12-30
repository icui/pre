import PreWorkspaceUI
import SwiftUI

/// The title bar button naming where this workspace's tasks, terminals and new chats run. A dot marks sync
/// paused on any of its hosts, and an arrow a sync that takes a while: spinners in the title bar mean
/// running chats and tasks. It doesn't say whether the host is reachable:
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
    /// Set once a sync has run for a second, so the ones made while saving don't flicker.
    @State private var showsActivity = false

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
        let paused = sync.toolbarNotice(root: root)
        let activity = showsActivity ? sync.hosts.list.hosts.lazy.compactMap { sync.activity[$0.id] }.first : nil
        let notice = [paused, activity].compactMap { $0 }.joined(separator: " ")
        Menu {
            choices
        } label: {
            HStack(spacing: 4) {
                Image(systemName: problem != nil ? "exclamationmark.triangle" : isLocal ? "desktopcomputer" : isWorktree ? "arrow.triangle.branch" : "server.rack")
                    .font(.titlebarSymbol(11, weight: .medium))
                    .overlay(alignment: .topTrailing) {
                        if paused != nil {
                            Circle().fill(.orange).frame(width: 6, height: 6).offset(x: 3, y: -3)
                        } else if activity != nil, problem == nil {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.system(size: 8, weight: .bold))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.accentColor)
                                .offset(x: 5, y: -4)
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
              + (notice.isEmpty ? "" : " " + notice))
        .accessibilityLabel(name.map { "Run On \($0)" } ?? "Run On, Choose Host")
        .accessibilityValue(notice)
        .accessibilityIdentifier("PreRunLocationButton")
        .task(id: sync.activity.isEmpty) {
            showsActivity = false
            guard !sync.activity.isEmpty, (try? await Task.sleep(for: .seconds(1))) != nil else { return }
            showsActivity = true
        }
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
