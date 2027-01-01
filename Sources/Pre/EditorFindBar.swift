import EditorCore
import PreWorkspaceUI

extension FileBuffer: FindBarController {
    var supportsReplace: Bool { true }
    var supportsUseSelectionForFind: Bool { true }
    var findDisplayName: String? { displayName }
    func presentFind(query: String?) { presentFindBar(showReplace: false, query: query) }
    func closeFind() { closeFindBar() }
    func countMatchesForUnifiedInput(pattern: String) -> DocumentMatchCount? {
        try? DocumentSearch.countMatches(
            pattern: pattern,
            in: storage.mutableString,
            options: findState.options,
            maxMatches: 1_000
        )
    }
}
