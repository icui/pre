#if os(iOS)
import SwiftUI

@main
struct PreiPadApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

private struct ContentView: View {
    var body: some View {
        NavigationSplitView {
            List {
                Label("Projects", systemImage: "folder")
                Label("Local Workspace", systemImage: "doc.text")
            }
            .navigationTitle("Pre")
        } detail: {
            ContentUnavailableView(
                "Pre for iPad",
                systemImage: "ipad.landscape",
                description: Text("Minimal iPad simulator shell.")
            )
        }
    }
}
#else
@main
enum PreiPadUnsupportedHost {
    static func main() {
        fatalError("PreiPad is an iPadOS target; build it with scripts/build-ipad-sim.sh.")
    }
}
#endif
