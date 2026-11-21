import EditorCore
import SwiftUI

@main
struct PreApp: App {
    var body: some Scene {
        WindowGroup(id: "workspace") {
            WorkspaceWindow()
        }
        .defaultSize(width: 1100, height: 720)
        // A thin title bar, about the height of Zed's.
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            SidebarCommands()
            PrototypeCommands()
        }
    }
}

/// Lets a person switch sidebar contents while the real entry sources don't exist yet.
/// Also settable at launch: `open Pre.app --args -PreSidebarFixture overflow`.
struct PrototypeCommands: Commands {
    @AppStorage(SidebarFixture.defaultsKey) private var fixture = SidebarFixture.midTask.rawValue
    @AppStorage(SidebarSeparator.defaultsKey) private var separator = SidebarSeparator.gapLine.rawValue

    var body: some Commands {
        CommandMenu("Prototype") {
            Picker("Sidebar Contents", selection: $fixture) {
                Text("Mid-task").tag(SidebarFixture.midTask.rawValue)
                Text("Overflow").tag(SidebarFixture.overflow.rawValue)
                Text("Minimal").tag(SidebarFixture.minimal.rawValue)
            }
            .pickerStyle(.inline)
            Divider()
            Picker("Group Separator", selection: $separator) {
                Text("Gap").tag(SidebarSeparator.gap.rawValue)
                Text("Line").tag(SidebarSeparator.line.rawValue)
                Text("Gap with Line").tag(SidebarSeparator.gapLine.rawValue)
            }
            .pickerStyle(.inline)
        }
    }
}

extension SidebarFixture {
    static let defaultsKey = "PreSidebarFixture"
}
