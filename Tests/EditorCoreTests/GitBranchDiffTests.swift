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

@Test func branchDiffConfiguredDefaultBranchAndNormalization() {
    let refs = [
        "refs/heads/main",
        "refs/heads/develop",
        "refs/remotes/origin/main",
        "refs/remotes/origin/develop",
        "refs/remotes/upstream/release/1.0",
    ]
    let configured = GitBranchDiff.automaticBase(
        pullRequestBase: nil,
        configuredDefaultBranch: "develop",
        remote: "origin",
        remoteHead: "refs/remotes/origin/main",
        refs: refs
    )
    #expect(configured?.ref == "refs/remotes/origin/develop" && configured?.source == .defaultBranch)

    let prWins = GitBranchDiff.automaticBase(
        pullRequestBase: "main",
        configuredDefaultBranch: "develop",
        remote: "origin",
        remoteHead: "refs/remotes/origin/main",
        refs: refs
    )
    #expect(prWins?.ref == "refs/remotes/origin/main" && prWins?.source == .pullRequest)

    let remotePrefixed = GitBranchDiff.automaticBase(
        pullRequestBase: nil,
        configuredDefaultBranch: "upstream/release/1.0",
        remote: "origin",
        remoteHead: "refs/remotes/origin/main",
        refs: refs
    )
    #expect(remotePrefixed?.ref == "refs/remotes/upstream/release/1.0" && remotePrefixed?.source == .defaultBranch)

    let explicitLocal = GitBranchDiff.automaticBase(
        pullRequestBase: nil,
        configuredDefaultBranch: "refs/heads/develop",
        remote: "origin",
        remoteHead: "refs/remotes/origin/main",
        refs: refs
    )
    #expect(explicitLocal?.ref == "refs/heads/develop" && explicitLocal?.source == .defaultBranch)

    let missingFallsBack = GitBranchDiff.automaticBase(
        pullRequestBase: nil,
        configuredDefaultBranch: "nonexistent",
        remote: "origin",
        remoteHead: "refs/remotes/origin/main",
        refs: refs
    )
    #expect(missingFallsBack?.ref == "refs/remotes/origin/main" && missingFallsBack?.source == .defaultBranch)

    #expect(GitBranchDiff.normalizedBranchName("  develop  ", remote: "origin") == "develop")
    #expect(GitBranchDiff.normalizedBranchName("origin/develop", remote: "origin") == "develop")
    #expect(GitBranchDiff.normalizedBranchName("upstream/release/1.0", remote: "origin", remotes: ["origin", "upstream"]) == "release/1.0")
    #expect(GitBranchDiff.normalizedBranchName("release/1.0", remote: "origin", remotes: ["origin", "upstream"]) == "release/1.0")
    #expect(GitBranchDiff.normalizedBranchName("refs/heads/release/1.0", remote: "origin") == "release/1.0")
    #expect(GitBranchDiff.normalizedBranchName("refs/remotes/origin/release/1.0", remote: "origin") == "release/1.0")
    #expect(GitBranchDiff.normalizedBranchName("   ", remote: "origin") == nil)
}
