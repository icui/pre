import EditorCore
import SwiftUI

/// The title shared by pane and popup headers. Native controls supply path menus and dragging.
public struct PaneTitle: View {
    let entry: SmartEntry?
    let provisional: Bool
    let iconColor: Color
    let postfix: String?

    public init(entry: SmartEntry?, provisional: Bool, iconColor: Color = PaneColors.secondary, postfix: String? = nil) {
        self.entry = entry
        self.provisional = provisional
        self.iconColor = iconColor
        self.postfix = postfix
    }

    public var body: some View {
        HStack(spacing: 5) {
            Label {
                Text(entry?.title ?? "Pane").italic(provisional)
            } icon: {
                EntryIconView(entry: entry, size: 13)
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(iconColor)
            }
            .lineLimit(1)
            .truncationMode(.middle)
            .font(PopupMetrics.headerTitleFont)

            if let postfix, !postfix.isEmpty {
                Text("— \(postfix)")
                    .font(PopupMetrics.headerDetailFont)
                    .foregroundStyle(iconColor)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
