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
}
