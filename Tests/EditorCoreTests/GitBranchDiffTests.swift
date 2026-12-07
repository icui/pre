import Foundation
import Testing
@testable import EditorCore

@Test func branchDiffParsesNameStatusWithRenamesAndOddPaths() {
    let records = ["M", "src/a.swift", "A", "new\nline", "D", "-gone", "R087", "old/b.txt", "new/b.txt", ""]
    let files = GitBranchDiff.parseNameStatus(Data(records.joined(separator: "\0").utf8))
    #expect(files == [
        .init(path: "src/a.swift", status: "M"),
        .init(path: "new\nline", status: "A"),
        .init(path: "-gone", status: "D"),
        .init(path: "new/b.txt", original: "old/b.txt", status: "R"),
    ])
}

@Test func branchDiffBasePrefersPullRequestThenRemoteHeadThenMain() {
    let refOutput = ["refs/heads/main", "refs/heads/feature", "refs/remotes/origin/HEAD",
                     "refs/remotes/origin/main", "refs/remotes/origin/release", ""].joined(separator: "\0")
    let refs = GitBranchDiff.refs(Data(refOutput.utf8))
    #expect(!refs.contains("refs/remotes/origin/HEAD"))
    let pr = GitBranchDiff.automaticBase(pullRequestBase: "release", remote: "origin",
                                         remoteHead: "refs/remotes/origin/main\n", refs: refs)
    #expect(pr?.ref == "refs/remotes/origin/release" && pr?.source == .pullRequest)
    let head = GitBranchDiff.automaticBase(pullRequestBase: nil, remote: "origin",
                                           remoteHead: "refs/remotes/origin/main\n", refs: refs)
    #expect(head?.ref == "refs/remotes/origin/main" && head?.source == .defaultBranch)
    let local = GitBranchDiff.automaticBase(pullRequestBase: nil, remote: nil, remoteHead: nil,
                                            refs: ["refs/heads/master", "refs/heads/feature"])
    #expect(local?.ref == "refs/heads/master")
    #expect(GitBranchDiff.automaticBase(pullRequestBase: nil, remote: nil, remoteHead: nil, refs: ["refs/heads/dev"]) == nil)
    #expect(GitBranchDiff.displayName("refs/remotes/origin/main") == "origin/main")
}
