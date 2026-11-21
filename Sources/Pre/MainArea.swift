import EditorCore
import SwiftUI

/// The main area. Views, splits and popups arrive in step 2; for now it shows the opened entry.
struct MainArea: View {
    let entry: SmartEntry?

    var body: some View {
        if let entry {
            ContentUnavailableView {
                Label(entry.title, systemImage: entry.kind.symbolName)
            } description: {
                Text(entry.detail ?? "This view isn't built yet.")
            }
        } else {
            ContentUnavailableView("No View Open", systemImage: "sidebar.left",
                                   description: Text("Choose an entry in the sidebar."))
        }
    }
}
