import Foundation
import Clibgit2

extension GitRepository {
    /// A complete v2 bundle for one branch. Index the pack before creating the ref.
    public static func cloneBundle(_ bundle: URL, into folder: URL, branch: String) throws {
        let file = try FileHandle(forReadingFrom: bundle)
        defer { try? file.close() }
        var header = Data()
        while !header.suffix(2).elementsEqual([10, 10]) {
            guard header.count < 4096, let byte = try file.read(upToCount: 1), !byte.isEmpty else {
                throw CocoaError(.fileReadCorruptFile)
            }
            header.append(byte)
        }
        let text = String(decoding: header, as: UTF8.self)
        let id = String(text.dropFirst("# v2 git bundle\n".count).prefix(40))
        let ref = "refs/heads/" + branch
        guard text == "# v2 git bundle\n\(id) \(ref)\n\n" else { throw CocoaError(.fileReadCorruptFile) }
        let repo = try create(at: folder, initialBranch: branch)
        var oid = git_oid()
        try GitError.check(git_oid_fromstr(&oid, id))
        var indexer: OpaquePointer?
        try GitError.check(git_indexer_new(&indexer, folder.appendingPathComponent(".git/objects/pack").path, 0, nil, nil))
        defer { git_indexer_free(indexer) }
        var progress = git_indexer_progress()
        while let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty {
            try data.withUnsafeBytes { try GitError.check(git_indexer_append(indexer, $0.baseAddress, $0.count, &progress)) }
        }
        try GitError.check(git_indexer_commit(indexer, &progress))
        var head: OpaquePointer?
        try GitError.check(git_reference_create(&head, repo.pointer, ref, &oid, 0, nil))
        defer { git_reference_free(head) }
        var options = git_checkout_options()
        try GitError.check(git_checkout_options_init(&options, UInt32(GIT_CHECKOUT_OPTIONS_VERSION)))
        options.checkout_strategy = GIT_CHECKOUT_SAFE.rawValue
        try withExtendedLifetime(repo) { try GitError.check(git_checkout_head(repo.pointer, &options)) }
    }
}
