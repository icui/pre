import EditorCore
import SwiftUI

extension EnvironmentValues {
    @Entry var collapsedGitGroups: Binding<Set<String>> = .constant([])
    @Entry public var openGitEntries: Set<String> = []
}

/// Which list the Changes pane shows.
public enum ChangesListKind: String, Sendable { case working, branch }

/// The Changes pane on both platforms: Working Changes or Branch Changes, with Commit History
/// beside it in wide panes and below it in narrow or tall ones. The divider position for each
/// arrangement, the chosen list and whether history shows are remembered.
public struct GitChangesLayout<Model: GitChangesModel, Accessory: View, Working: View, Branch: View, History: View>: View {
    @AppStorage(ChangesLayoutKeys.showsHistory) private var showsHistory = true
    @AppStorage(ChangesLayoutKeys.list) private var chosenList = ChangesListKind.working
    @AppStorage("changes.sideBySideFraction") private var sideBySideFraction = 0.6
    @AppStorage("changes.stackedFraction") private var stackedFraction = 0.6

    @State private var collapsed = Set<String>()
    @ObservedObject var model: Model
    let repo: GitWorkspace
    let accessory: Accessory
    let workingChanges: Working
    let branchChanges: Branch
    let history: History

    public init(model: Model, repo: GitWorkspace, @ViewBuilder accessory: () -> Accessory,
                @ViewBuilder workingChanges: () -> Working, @ViewBuilder branchChanges: () -> Branch,
                @ViewBuilder history: () -> History) {
        self.model = model
        self.repo = repo
        self.accessory = accessory()
        self.workingChanges = workingChanges()
        self.branchChanges = branchChanges()
        self.history = history()
    }

    public var body: some View {
        GeometryReader { geometry in
            let sideBySide = geometry.size.width >= 720 && geometry.size.width > geometry.size.height
            VStack(spacing: 0) {
                VStack(spacing: 6) {
                    GitRepositoryBar(model: model, repo: repo)
                    accessory
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
                HStack {
                    let picker = Picker("Changes", selection: $chosenList) {
                        Text("Working Changes").tag(ChangesListKind.working)
                        Text("Branch Changes").tag(ChangesListKind.branch)
                    }
                    .labelsHidden()
                    ViewThatFits(in: .horizontal) {
                        picker.pickerStyle(.tabs).fixedSize()
                        picker.pickerStyle(.menu)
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
        .environment(\.collapsedGitGroups, $collapsed)
        .environment(\.openGitEntries, model.area.shownEntries)
        .onChange(of: model.gitActionError) { _, error in if error != nil { chosenList = .working } }
        .onChange(of: model.branchMerge) { _, merge in if merge != nil { chosenList = .working } }
        .onChange(of: repo.operation) { _, operation in if operation != nil { chosenList = .working } }
    }

    @ViewBuilder private var changesList: some View {
        switch chosenList {
        case .working: workingChanges
        case .branch: branchChanges
        }
    }

    private func historySplit(sideBySide: Bool) -> some View {
        GeometryReader { geometry in
            let divider: CGFloat = 1
            let handle: CGFloat = 8
            let extent = sideBySide ? geometry.size.width : geometry.size.height
            let available = max(0, extent - divider)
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
                Rectangle()
                    .fill(.separator)
                    .frame(width: sideBySide ? divider : nil, height: sideBySide ? nil : divider)
                    .overlay {
                        Color.clear
                            .frame(width: sideBySide ? handle : nil, height: sideBySide ? nil : handle)
                            .resizeHandle(sideBySide: sideBySide)
                            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("changesSplit"))
                                .onChanged { drag in
                                    resize((sideBySide ? drag.location.x : drag.location.y) - divider / 2)
                                })
                            .accessibilityElement()
                            .accessibilityLabel("Commit history divider")
                            .accessibilityValue(Text(length / max(available, 1), format: .percent))
                            .accessibilityAdjustableAction { direction in
                                resize(length + (direction == .increment ? 0.05 : -0.05) * available)
                            }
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
    /// A `ChangesListKind`.
    public static let list = "changes.list"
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
