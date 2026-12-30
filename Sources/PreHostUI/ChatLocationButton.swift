import EditorCore
import PreWorkspaceUI
import SwiftUI

/// The chat header's button naming where the chat runs. Until the first message its menu is Run On, which
/// the chat still follows. After that the chat stays put, and the menu acts on its place.
public struct ChatLocationButton<Choices: View>: View {
    @ObservedObject private var sync: HostSync
    private let root: URL?
    private let place: RunDestinationPreference
    private let runOn: RunDestinationPreference?
    private let isStarted: Bool
    private let problem: String?
    private let localChanges: Int?
    private let showsName: Bool
    private let runNewWorkHere: () -> Void
    private let showChanges: (() -> Void)?
    private let choices: Choices

    /// `runOn` is nil when no place is chosen for new work, `problem` says why nothing can start in `place`,
    /// and `showChanges` is nil without a Git repository. `choices` are Run On's.
    public init(sync: HostSync, root: URL?, place: RunDestinationPreference, runOn: RunDestinationPreference?, isStarted: Bool,
                problem: String?, localChanges: Int?, showsName: Bool, runNewWorkHere: @escaping () -> Void,
                showChanges: (() -> Void)?, @ViewBuilder choices: () -> Choices) {
        self.sync = sync
        self.root = root
        self.place = place
        self.runOn = runOn
        self.isStarted = isStarted
        self.problem = problem
        self.localChanges = localChanges
        self.showsName = showsName
        self.runNewWorkHere = runNewWorkHere
        self.showChanges = showChanges
        self.choices = choices()
    }

    private var differs: Bool {
        isStarted && (runOn == nil || place.host.hostID != runOn?.host.hostID || place.worktree?.id != runOn?.worktree?.id)
    }

    /// Known only for this device's folder and worktrees; the synced copy's list is compared in Changes.
    private var changeCount: Int? {
        guard let host = place.host.hostID else { return localChanges }
        guard let worktree = place.worktree, let root else { return nil }
        return sync.worktrees(root: root, host: host).first { $0.id == worktree.id }?.changedFiles
    }

    private var newWork: String {
        runOn.map { "New work runs on \($0.title)." } ?? "No place is chosen for new work."
    }

    public var body: some View {
        Menu {
            if isStarted {
                Section {
                    if differs {
                        Button("Run New Work Here", systemImage: "arrow.right.circle", action: runNewWorkHere)
                            .disabled(problem != nil)
                    }
                    if let showChanges {
                        Button(changeCount.map { $0 > 0 ? "Show Changes (\($0))" : "Show Changes" } ?? "Show Changes",
                               systemImage: "plusminus", action: showChanges)
                    }
                } header: {
                    Text("This chat stays on \(place.title)." + (differs ? "\n" + newWork : ""))
                }
            } else {
                choices
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: place.worktree != nil ? "arrow.triangle.branch" : place.host == .thisMac ? "desktopcomputer" : "server.rack")
                if showsName {
                    Text(place.title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 180)
                }
            }
            .foregroundStyle(differs ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(PaneColors.secondary))
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(FlatToolbarButtonStyle(flexibleWidth: true, elevatesWhenPressed: true))
        .font(PopupMetrics.headerControlFont)
        .fixedSize()
        .help("This chat runs on \(place.title)." + (differs ? " " + newWork : ""))
        .accessibilityLabel("Chat location, \(place.title)")
        .accessibilityValue(differs ? newWork : "")
        .accessibilityIdentifier("PreChatLocationButton")
    }
}
