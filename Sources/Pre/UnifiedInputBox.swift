import SwiftUI

/// The single place to search, create and run. Its popover sheet comes in step 5.
struct UnifiedInputBox: View {
    @Binding var text: String
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search, create, run", text: $text)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .onExitCommand { text = ""; isFocused = false }
        }
        .padding(.horizontal, 9)
        .frame(height: 30)
        .background {
            // Opaque base so nothing behind the box shows through, tinted like a sidebar row.
            RoundedRectangle(cornerRadius: 9).fill(Color(nsColor: .controlBackgroundColor))
            RoundedRectangle(cornerRadius: 9).fill(.fill.quaternary)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(isFocused ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator), lineWidth: isFocused ? 2 : 0.5)
        }
        .contentShape(.rect)
        .onTapGesture { isFocused = true }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Unified input")
    }
}
