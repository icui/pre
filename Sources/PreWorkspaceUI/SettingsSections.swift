import EditorCore
import SwiftUI

/// Settings › General › Panes.
public struct PanesSettingsSection: View {
    public static let keys = [SettingKey.utilitiesOpenAsPopups.rawValue, SettingKey.commandBarOpensPopups.rawValue]
    let context: SettingsEditContext

    public init(context: SettingsEditContext) { self.context = context }

    public var body: some View {
        if context.matchesAny(Self.keys) {
            Section("Panes") {
                SettingSwitchRow(.utilitiesOpenAsPopups, context: context)
                SettingSwitchRow(.commandBarOpensPopups, context: context)
            }
        }
    }
}

/// Settings › Editor › Diffs.
public struct DiffSettingsSection: View {
    public static let keys = [SettingKey.editorDiffLayout.rawValue]
    let context: SettingsEditContext

    public init(context: SettingsEditContext) { self.context = context }

    public var body: some View {
        if context.matchesAny(Self.keys) {
            Section("Diffs") {
                SettingPickerRow(.editorDiffLayout, context: context)
            }
        }
    }
}
