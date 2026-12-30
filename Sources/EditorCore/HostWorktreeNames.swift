import Foundation

/// Short branch names Pre makes up for new worktrees, such as `quiet-harbor`.
public enum HostWorktreeNames {
    private static let first = ["amber", "bold", "brisk", "calm", "clear", "cool", "crisp", "dawn", "deep", "early", "fair", "fresh", "gentle", "gold",
                                "green", "keen", "light", "lucky", "mellow", "misty", "neat", "noble", "plain", "proud", "quick", "quiet", "rapid",
                                "silver", "soft", "solid", "still", "sunny", "swift", "tidy", "warm", "wild", "wise"]
    private static let second = ["arch", "bay", "beam", "birch", "bridge", "brook", "cedar", "cliff", "cloud", "coast", "cove", "creek", "dune", "falls",
                                 "fern", "field", "grove", "harbor", "hill", "lake", "leaf", "maple", "meadow", "mesa", "moss", "oak", "path", "peak",
                                 "pine", "pond", "reef", "ridge", "river", "shore", "stone", "trail", "vale", "wave", "willow"]

    /// Names no branch in `taken` has, for the host to use the first that's free there too.
    public static func candidates(avoiding taken: Set<String>, count: Int = 20) -> [String] {
        let taken = Set(taken.map { $0.lowercased() })
        var names: [String] = []
        while names.count < count {
            var name = first.randomElement()! + "-" + second.randomElement()!
            // Enough of them are taken that a plain pair may not be left.
            if taken.contains(name) { name += "-\(Int.random(in: 2...9999))" }
            if !taken.contains(name), !names.contains(name) { names.append(name) }
        }
        return names
    }

    /// Why `name` can't be a new branch beside those in `taken`, or nil when it can. Follows `git check-ref-format`.
    public static func problem(with name: String, taken: Set<String>) -> String? {
        if name.isEmpty { return "Enter a name." }
        let isForbidden = name.unicodeScalars.contains { $0.value <= 32 || $0.value == 127 || "~^:?*[\\".unicodeScalars.contains($0) }
        let hasBadPart = name.split(separator: "/", omittingEmptySubsequences: false).contains { $0.isEmpty || $0.hasPrefix(".") || $0.hasSuffix(".lock") }
        if isForbidden || hasBadPart || name.contains("..") || name.contains("@{") || name.hasPrefix("-") || name.hasSuffix(".") || name == "@" || name == "HEAD" {
            return "“\(name)” can’t be a branch name. Use letters, numbers, hyphens and slashes, without spaces."
        }
        let own = name.lowercased()
        // Git can't keep both `topic` and `topic/one`.
        for branch in taken.sorted() {
            let other = branch.lowercased()
            if other == own { return "There’s already a branch named “\(branch)”. Enter another name." }
            if other.hasPrefix(own + "/") || own.hasPrefix(other + "/") {
                return "Git can’t have “\(name)” beside the branch “\(branch)”. Enter another name."
            }
        }
        return nil
    }
}
