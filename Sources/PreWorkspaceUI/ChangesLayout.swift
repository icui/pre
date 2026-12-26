import SwiftUI

/// Which list the Changes pane shows.
public enum ChangesListKind: String, Sendable { case working, branch, remote }

/// The Changes pane on both platforms: Working Changes, Branch Changes or, with a synced copy on a host, Remote Changes, with Commit History
/// beside it in wide panes and below it in narrow or tall ones. The divider position for each
/// arrangement, the chosen list and whether history shows are remembered.
public struct GitChangesLayout<Working: View, Branch: View, Remote: View, History: View>: View {
    @AppStorage(ChangesLayoutKeys.showsHistory) private var showsHistory = true
    @AppStorage("changes.list") private var chosenList = ChangesListKind.working
    @AppStorage("changes.sideBySideFraction") private var sideBySideFraction = 0.6
    @AppStorage("changes.stackedFraction") private var stackedFraction = 0.6

    let workingChanges: Working
    let branchChanges: Branch
    /// Nil when no host has a synced copy.
    let remoteChanges: Remote?
    let history: History

    public init(@ViewBuilder workingChanges: () -> Working, @ViewBuilder branchChanges: () -> Branch,
                remoteChanges: Remote?, @ViewBuilder history: () -> History) {
        self.workingChanges = workingChanges()
        self.branchChanges = branchChanges()
        self.remoteChanges = remoteChanges
        self.history = history()
    }

    private var list: ChangesListKind { chosenList == .remote && remoteChanges == nil ? .working : chosenList }

    public var body: some View {
        GeometryReader { geometry in
            let sideBySide = geometry.size.width >= 720 && geometry.size.width > geometry.size.height
            VStack(spacing: 0) {
                HStack {
                    CardHeaderCapsule(accessibilityLabel: "Changes") {
                        ToolbarTextSegment(
                            title: "Working Changes",
                            isSelected: list == .working,
                            helpText: "Uncommitted edits in the working tree"
                        ) {
                            chosenList = .working
                        }
                        ToolbarTextSegment(
                            title: "Branch Changes",
                            isSelected: list == .branch,
                            helpText: "What this branch’s commits change against a base branch"
                        ) {
                            chosenList = .branch
                        }
                        if remoteChanges != nil {
                            ToolbarTextSegment(
                                title: "Remote Changes",
                                isSelected: list == .remote,
                                helpText: "Files changed in the synced copy on a host"
                            ) {
                                chosenList = .remote
                            }
                        }
                    }
                    Spacer()
                    let historyAction = showsHistory ? "Hide Commit History" : "Show Commit History"
                    Button {
                        showsHistory.toggle()
                    } label: {
                        Label(historyAction, systemImage: "clock.arrow.circlepath")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(FlatToolbarButtonStyle())
                    .help(historyAction)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                Divider()
                if !showsHistory {
                    changesList
                } else {
                    historySplit(sideBySide: sideBySide)
                }
            }
        }
    }

    @ViewBuilder private var changesList: some View {
        switch list {
        case .working: workingChanges
        case .branch: branchChanges
        case .remote: remoteChanges
        }
    }

    private func historySplit(sideBySide: Bool) -> some View {
        GeometryReader { geometry in
            let handle: CGFloat = 8
            let extent = sideBySide ? geometry.size.width : geometry.size.height
            let available = max(0, extent - handle)
            let fraction = sideBySide ? $sideBySideFraction : $stackedFraction
            let minimum = min(sideBySide ? 350.0 : 60.0, available / 2)
            let maximum = available - min(sideBySide ? 220.0 : 60.0, available / 2)
            let length = min(max(available * fraction.wrappedValue, minimum), maximum)
            let resize: (CGFloat) -> Void = { position in
                guard available > 0 else { return }
                fraction.wrappedValue = min(max(position, minimum), maximum) / available
            }
            let layout = sideBySide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                changesList
                    .frame(width: sideBySide ? length : nil, height: sideBySide ? nil : length)
                Color.clear
                    .overlay {
                        Rectangle().fill(.separator)
                            .frame(width: sideBySide ? 1 : nil, height: sideBySide ? nil : 1)
                    }
                    .frame(width: sideBySide ? handle : nil, height: sideBySide ? nil : handle)
                    .resizeHandle(sideBySide: sideBySide)
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("changesSplit"))
                        .onChanged { drag in
                            resize((sideBySide ? drag.location.x : drag.location.y) - handle / 2)
                        })
                    .accessibilityElement()
                    .accessibilityLabel("Commit history divider")
                    .accessibilityValue(Text(length / max(available, 1), format: .percent))
                    .accessibilityAdjustableAction { direction in
                        resize(length + (direction == .increment ? 0.05 : -0.05) * available)
                    }
                    .zIndex(1)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Commit History").font(.headline).padding(.horizontal, 12).padding(.top, 6)
                    history
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .coordinateSpace(name: "changesSplit")
        }
    }
}

/// Defaults keys other code sets, such as Show Commit History in Changes.
public enum ChangesLayoutKeys {
    public static let showsHistory = "changes.showCommitHistory"
}

private extension View {
    /// The divider's hit area: its own frame with a resize pointer on the Mac, wider for a finger on iPad.
    @ViewBuilder func resizeHandle(sideBySide: Bool) -> some View {
        #if os(macOS)
        contentShape(Rectangle()).pointerStyle(sideBySide ? .columnResize : .rowResize)
        #else
        contentShape(Rectangle().inset(by: -8))
        #endif
    }
}
