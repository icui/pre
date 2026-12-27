import SwiftUI

/// A `DisclosureGroup` whose whole label row toggles it. On macOS the stock control
/// only responds to clicks on its small chevron, which makes rows such as
/// Settings › Agents › Advanced hard to hit.
public struct ClickableDisclosureGroup<Label: View, Content: View>: View {
    @Binding var isExpanded: Bool
    @ViewBuilder var content: () -> Content
    @ViewBuilder var label: () -> Label

    public init(isExpanded: Binding<Bool>,
         @ViewBuilder content: @escaping () -> Content,
         @ViewBuilder label: @escaping () -> Label) {
        _isExpanded = isExpanded
        self.content = content
        self.label = label
    }

    public var body: some View {
        DisclosureGroup(isExpanded: $isExpanded, content: content) {
            label()
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.15)) { isExpanded.toggle() }
                }
        }
    }
}

extension ClickableDisclosureGroup where Label == Text {
    public init(_ title: String, isExpanded: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) {
        self.init(isExpanded: isExpanded, content: content) { Text(title) }
    }
}
