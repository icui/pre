import Foundation
import SwiftUI

/// Whether the sidebar is hidden, saved on this device for each project. A project without a
/// saved choice, and a window without a project, use the latest choice.
public enum SidebarVisibility {
    private static let lastKey = "lastSidebarHidden"
    private static func key(_ project: String) -> String { "sidebarHidden:" + project }

    public static func isHidden(project: String?) -> Bool {
        let defaults = UserDefaults.standard
        if let project, let saved = defaults.object(forKey: key(project)) as? Bool { return saved }
        return defaults.bool(forKey: lastKey)
    }

    public static func save(_ visibility: NavigationSplitViewVisibility, project: String?) {
        let isHidden = visibility == .detailOnly
        if let project {
            // Restoring a project's saved choice also lands here. It isn't a new choice, so it
            // must not replace the latest one.
            guard UserDefaults.standard.object(forKey: key(project)) as? Bool != isHidden else { return }
            UserDefaults.standard.set(isHidden, forKey: key(project))
        }
        UserDefaults.standard.set(isHidden, forKey: lastKey)
    }
}
