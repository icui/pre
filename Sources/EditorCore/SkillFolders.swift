import Foundation

public extension SkillCatalog {
    /// Global user skills folder (`~/Library/Application Support/Pre/skills`; see `AppSupport`).
    static func defaultGlobalFolder() -> URL? {
        AppSupport.folder().appending(path: "skills", directoryHint: .isDirectory)
    }
}
