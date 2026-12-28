import SwiftUI

/// The chat's profile, beside the model picker. Shown only when it isn't the default account.
public struct ChatProfileLabel: View {
    private let name: String
    private let openProfiles: () -> Void

    public init(name: String, openProfiles: @escaping () -> Void) {
        self.name = name
        self.openProfiles = openProfiles
    }

    public var body: some View {
        Button(action: openProfiles) {
            Text(name)
                .font(.caption)
                .foregroundStyle(.paneSecondary)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.quaternary, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("Agent profile \u{201C}\(name)\u{201D}. Click to open Settings › Agents › Profiles.")
        .accessibilityLabel("Agent profile \(name)")
        .accessibilityHint("Opens profile settings")
    }
}
