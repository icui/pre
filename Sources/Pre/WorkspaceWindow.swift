import Combine
import EditorCore
import SwiftUI

/// Per-window state. `@State` is a macro in the macOS 27 SDK and the Command Line Tools ship
/// no SwiftUI macro plugin, so window state lives in an `ObservableObject` held by `@StateObject`.
@MainActor
final class WorkspaceWindowModel: ObservableObject {
    @Published var selection: SmartEntry.ID?
    @Published var columnVisibility = NavigationSplitViewVisibility.all
    @Published var inputText = ""
}

/// One window: the smart-entry sidebar and the main area. Each window owns its own state.
struct WorkspaceWindow: View {
    @AppStorage(SidebarFixture.defaultsKey) private var fixtureName = SidebarFixture.midTask.rawValue
    @StateObject private var model = WorkspaceWindowModel()

    private var list: SidebarList {
        SidebarList(entries: (SidebarFixture(rawValue: fixtureName) ?? .midTask).entries)
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $model.columnVisibility) {
            SmartEntrySidebar(list: list, selection: $model.selection, inputText: $model.inputText)
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 360)
                .toolbar(removing: .sidebarToggle)
                // The sidebar's toolbar item stays beside the traffic lights when the sidebar
                // collapses, so one button serves both states. While the sidebar is shown, a
                // flexible spacer pushes it to the sidebar's trailing edge.
                .toolbar {
                    ToolbarSpacer(.flexible, placement: .primaryAction)
                    ToolbarItem(placement: .primaryAction) {
                        SidebarToggleButton(columnVisibility: $model.columnVisibility)
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
        } detail: {
            MainArea(entry: model.selection.flatMap { list.entry(id: $0) })
        }
        .navigationTitle("Pre")
        .onChange(of: fixtureName) { model.selection = nil }
    }
}
