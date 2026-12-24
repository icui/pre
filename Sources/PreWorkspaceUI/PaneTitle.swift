import EditorCore
import SwiftUI

/// The title shared by pane and popup headers. Native controls supply path menus and dragging.
public struct PaneTitle: View {
    let entry: SmartEntry?
    let provisional: Bool
    let iconColor: Color

    public init(entry: SmartEntry?, provisional: Bool, iconColor: Color = PaneColors.secondary) {
        self.entry = entry
        self.provisional = provisional
        self.iconColor = iconColor
    }

    public var body: some View {
        Label {
            Text(entry?.title ?? "Pane").italic(provisional)
        } icon: {
            EntryIconView(entry: entry, size: 13)
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(iconColor)
        }
        .lineLimit(1)
        .truncationMode(.middle)
        .font(.headline)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
