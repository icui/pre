import Darwin
import EditorCore
import Foundation

// pre-git-contract: runs the Git contract's cases against host Git and, when built with
// PRE_EMBEDDED_GIT=1, embedded Git (libgit2), on fresh fixture repositories from
// scripts/git-fixtures.sh. Run it through scripts/git-contract.sh.
//   pre-git-contract [--record] [--filter <text>] [--keep]
// --record   writes host results to Tests/GitContract/host-reference.json
// --filter   runs only cases whose ID contains the text
// --keep     leaves the fixture copies in build/git-contract/work for inspection

struct CaseResult: Codable, Equatable {
    /// pass, fail, differs, missing, unsupported or deferred.
    var status: String
    var detail: String = ""
    var value: [String]?
    var state: [String]?
}

struct Reference: Codable {
    var gitVersion: String
    var cases: [String: CaseResult]
}

struct Report: Codable {
    var gitVersion: String
    var backends: [String]
    var cases: [String: [String: CaseResult]]
}

let arguments = CommandLine.arguments.dropFirst()
let record = arguments.contains("--record")
let keep = arguments.contains("--keep")
let filter = arguments.firstIndex(of: "--filter").flatMap { arguments.index(after: $0) < arguments.endIndex ? arguments[arguments.index(after: $0)] : nil }
let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let fixtureScript = root.appending(path: "scripts/git-fixtures.sh")
let referenceFile = root.appending(path: "Tests/GitContract/host-reference.json")
let outputDir = root.appending(path: "build/git-contract")
let workDir = outputDir.appending(path: "work")

guard FileManager.default.fileExists(atPath: fixtureScript.path) else {
    FileHandle.standardError.write(Data("Run from the repository root (no scripts/git-fixtures.sh here).\n".utf8))
    exit(2)
}

// Same identity, dates and configuration for every Git process, host and fixtures alike.
for (key, value) in [
    "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "LC_ALL": "C", "GIT_TERMINAL_PROMPT": "0",
    "GIT_AUTHOR_NAME": Fixed.name, "GIT_AUTHOR_EMAIL": Fixed.email,
    "GIT_COMMITTER_NAME": Fixed.name, "GIT_COMMITTER_EMAIL": Fixed.email,
    "GIT_AUTHOR_DATE": "@\(Int(Fixed.date.timeIntervalSince1970)) +0000",
    "GIT_COMMITTER_DATE": "@\(Int(Fixed.date.timeIntervalSince1970)) +0000"
] { setenv(key, value, 1) }

try? FileManager.default.removeItem(at: workDir)
try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
let emptyConfig = workDir.appending(path: "empty-config", directoryHint: .isDirectory)
try FileManager.default.createDirectory(at: emptyConfig, withIntermediateDirectories: true)

var backends: [any GitContractBackend] = [ServiceBackend.host]
#if PRE_EMBEDDED_GIT
backends.append(ServiceBackend.embedded(emptyConfigDirectory: emptyConfig))
#else
print("Embedded Git isn't built into this binary; run scripts/git-contract.sh for both backends.")
#endif

let gitVersion = (await HostGit.run(["--version"], in: root)).stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
let cases = contractCases.filter { filter == nil || $0.id.contains(filter!) }

func performAll(_ op: WriteOp, _ backend: any GitContractBackend, _ repo: URL) async throws -> [String] {
    switch op {
    case .sequence(let ops):
        var values: [String] = []
        for op in ops { values += try await performAll(op, backend, repo) }
        return values
    case .writeFile(let path, let text):
        try Data(text.utf8).write(to: repo.appending(path: path))
        return []
    case .removeFile(let path):
        try FileManager.default.removeItem(at: repo.appending(path: path))
        return []
    case .repoGit(let args):
        try await hostGit(args, in: repo)
        return []
    case .originGit(let args):
        try await hostGit(args, in: origin(of: repo))
        return []
    case .originCommit(let path, let text, let message):
        let scratch = repo.deletingLastPathComponent().appending(path: "origin-scratch", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: scratch)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await hostGit(["clone", "-q", origin(of: repo).path, scratch.path], in: repo.deletingLastPathComponent())
        try Data(text.utf8).write(to: scratch.appending(path: path))
        try await hostGit(["add", "--", path], in: scratch)
        try await hostGit(["commit", "-q", "--no-verify", "-m", message], in: scratch)
        try await hostGit(["push", "-q", "origin", "main"], in: scratch)
        return []
    case .originRefs:
        let refs = await HostGit.run(["for-each-ref", "--format=%(refname) %(objectname)%00"], in: origin(of: repo))
        return Observer.records(refs.stdout).map { "origin \($0)" }
    case .returnCommits(let steps):
        return try await returnCommits(steps, backend, repo)
    case .takeCommits(let steps):
        return try await takeCommits(steps, backend, repo)
    default:
        return try await backend.perform(op, repo)
    }
}

/// The host's side is host Git for every backend, as Pre Server makes its bundles.
func returnCommits(_ steps: [ReturnStep], _ backend: any GitContractBackend, _ repo: URL) async throws -> [String] {
    guard let branches = (backend as? ServiceBackend)?.branches else { throw ContractError.notImplemented("returning commits") }
    let host = repo.deletingLastPathComponent().appending(path: "worktree", directoryHint: .isDirectory)
    let bundle = repo.deletingLastPathComponent().appending(path: "return.bundle")
    try await hostGit(["clone", "-q", repo.path, host.path], in: repo.deletingLastPathComponent())
    try await hostGit(["switch", "-q", "-c", "quiet-harbor"], in: host)
    var left: CommitID?, values: [String] = []

    func refs() async -> [String] { await Observer.state(repo).filter { $0.hasPrefix("ref ") } }
    func commit(_ name: String, in folder: URL) async throws -> CommitID {
        try CommitID(await HostGit.run(["rev-parse", name], in: folder).stdoutText.trimmingCharacters(in: .newlines))
    }
    func bring(cut: Bool = false) async throws {
        let tip = try CommitID(await HostGit.run(["rev-parse", "HEAD"], in: host).stdoutText.trimmingCharacters(in: .newlines))
        let known = try await branches.known(tip, repo)
        values.append("here \(known.isHere)")
        if !known.isHere {
            var range = [BranchTransferGit.bundled(tip)]
            for have in known.tips where await HostGit.run(["cat-file", "-e", have.value], in: host).outcome.isSuccess { range.append("^\(have)") }
            try await hostGit(["update-ref", BranchTransferGit.bundled(tip), tip.value], in: host)
            let made = await HostGit.run(["bundle", "create", "--quiet", bundle.path, "--stdin"], in: host, stdin: Data((range.joined(separator: "\n") + "\n").utf8))
            guard made.outcome.isSuccess else { throw ContractError.failed("harness bundle: \(HostGit.message(made))") }
            if cut {
                let data = try Data(contentsOf: bundle)
                try data.prefix(data.count / 2).write(to: bundle)
                let before = await refs()
                do { try await branches.receive(bundle, tip, "one", repo) } catch {
                    values.append("cut refused, refs \(sameLines(before, await refs()) ? "unchanged" : "changed")")
                    return
                }
                throw ContractError.failed("accepted part of a transfer")
            }
        }
        try await branches.receive(known.isHere ? nil : bundle, tip, "one", repo)
        let hold = try await branches.move("quiet-harbor", tip, left, repo)
        if hold == nil { left = tip }
        values.append("hold \(hold?.rawValue ?? "none")")
        values += await refs().filter { $0.hasPrefix("ref refs/heads/quiet-harbor ") }
    }

    for step in steps {
        switch step {
        case .commit(let path, let text):
            try Data(text.utf8).write(to: host.appending(path: path))
            try await hostGit(["add", "--", path], in: host)
            try await hostGit(["commit", "-q", "-m", path], in: host)
        case .commitBinary(let path, let size):
            var seed: UInt64 = 42
            let bytes = (0..<size).map { _ in seed = seed &* 6364136223846793005 &+ 1442695040888963407; return UInt8(truncatingIfNeeded: seed >> 33) }
            try Data(bytes).write(to: host.appending(path: path))
            try await hostGit(["add", "--", path], in: host)
            try await hostGit(["commit", "-q", "-m", path], in: host)
        case .host(let args): try await hostGit(args, in: host)
        case .here(let args): try await hostGit(args, in: repo)
        case .hereFile(let path, let text): try Data(text.utf8).write(to: repo.appending(path: path))
        case .bring: try await bring()
        case .bringCut: try await bring(cut: true)
        case .mergeHost, .mergeBranch: throw ContractError.failed("\(step) isn’t for returning commits")
        case .compare:
            let tip = try await commit("HEAD", in: host), head = try await commit("HEAD", in: repo)
            values.append("branch \(try await branches.tip("quiet-harbor", repo)?.value ?? "none")")
            values.append("contained \(try await branches.contains(tip, head, repo))")
            if try await branches.known(tip, repo).isHere { values.append("clean \(try await branches.mergesCleanly(tip, repo))") }
        case .takeRewritten, .deleteBranch:
            var new: CommitID?
            if case .takeRewritten = step { new = try await commit("HEAD", in: host) }
            do {
                guard let old = left else { throw ContractError.failed("nothing was brought yet") }
                try await branches.replace("quiet-harbor", old, new, repo)
                if new != nil { left = new }
                values.append("replaced")
            } catch { values.append("refused") }
            values += await refs().filter { $0.hasPrefix("ref refs/heads/quiet-harbor ") }
        }
    }
    return values
}

/// As above, for the host's own copy of a branch that's here too.
func takeCommits(_ steps: [ReturnStep], _ backend: any GitContractBackend, _ repo: URL) async throws -> [String] {
    guard let transfers = (backend as? ServiceBackend)?.transfers else { throw ContractError.notImplemented("taking commits") }
    let host = repo.deletingLastPathComponent().appending(path: "worktree", directoryHint: .isDirectory)
    let bundle = repo.deletingLastPathComponent().appending(path: "take.bundle"), id = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
    try await hostGit(["clone", "-q", repo.path, host.path], in: repo.deletingLastPathComponent())
    var values: [String] = []
    func refs() async -> [String] { await Observer.state(repo).filter { $0.hasPrefix("ref ") } }
    func line(_ args: [String], in folder: URL) async -> String { await HostGit.run(args, in: folder).stdoutText.trimmingCharacters(in: .newlines) }

    func bring(cut: Bool = false) async throws {
        let tip = try CommitID(await line(["rev-parse", "HEAD"], in: host)), branch = await line(["symbolic-ref", "--short", "HEAD"], in: host)
        let known = try await transfers.known(tip, repo)
        values.append("here \(known.isHere)")
        if !known.isHere {
            var range = [BranchTransferGit.bundled(tip)]
            for have in known.tips where await HostGit.run(["cat-file", "-e", have.value], in: host).outcome.isSuccess { range.append("^\(have)") }
            try await hostGit(["update-ref", BranchTransferGit.bundled(tip), tip.value], in: host)
            let made = await HostGit.run(["bundle", "create", "--quiet", bundle.path, "--stdin"], in: host, stdin: Data((range.joined(separator: "\n") + "\n").utf8))
            guard made.outcome.isSuccess else { throw ContractError.failed("harness bundle: \(HostGit.message(made))") }
        }
        if cut {
            let data = try Data(contentsOf: bundle), before = await refs()
            try data.prefix(data.count / 2).write(to: bundle)
            do { try await transfers.receive(bundle, tip, id, branch, repo) } catch {
                values.append("cut refused, refs \(sameLines(before, await refs()) ? "unchanged" : "changed")")
                return
            }
            throw ContractError.failed("accepted part of a transfer")
        }
        try await transfers.receive(known.isHere ? nil : bundle, tip, id, branch, repo)
        guard let local = try await transfers.tip(branch, repo) else { throw ContractError.failed("no \(branch) here") }
        values.append("relation \(try await transfers.relation(local, tip, repo))")
        values.append("holders \(try await transfers.holders(tip, repo))")
        values.append("only here \(try await transfers.subjects(local, tip, repo)), only there \(try await transfers.subjects(tip, local, repo))")
        values.append("conflicts \(try await transfers.conflicts(local, tip, repo))")
        do { values.append("in the way \(try await transfers.fastForward(branch, tip, repo))") } catch { values.append("refused \(error.localizedDescription)") }
        values += await refs()
        values.append("status " + (await line(["status", "--porcelain", "--ignored"], in: repo)).replacingOccurrences(of: "\n", with: ", "))
    }

    for step in steps {
        switch step {
        case .commit(let path, let text):
            try Data(text.utf8).write(to: host.appending(path: path))
            try await hostGit(["add", "-f", "--", path], in: host)
            try await hostGit(["commit", "-q", "-m", path], in: host)
        case .host(let args): try await hostGit(args, in: host)
        case .here(let args): try await hostGit(args, in: repo)
        case .hereFile(let path, let text): try Data(text.utf8).write(to: repo.appending(path: path))
        case .bring: try await bring()
        case .bringCut: try await bring(cut: true)
        case .mergeHost, .mergeBranch:
            guard let service = (backend as? ServiceBackend)?.service(repo) else { throw ContractError.notImplemented("merging a commit") }
            do {
                if case .mergeBranch(let name) = step { try await service.merge(name) } else {
                    try await service.mergeCommit(await line(["rev-parse", "HEAD"], in: host), message: "Merge both sides")
                }
            } catch { values.append("merge stopped") }
            values.append("merged " + (await line(["log", "-1", "--format=%s %P"], in: repo)))
            values.append("status " + (await line(["status", "--porcelain"], in: repo)).replacingOccurrences(of: "\n", with: ", "))
        default: throw ContractError.failed("\(step) isn’t for taking commits")
        }
    }
    return values
}

/// The bare remote the fixture script made beside a `remote` scenario.
func origin(of repo: URL) -> URL {
    repo.deletingLastPathComponent().appending(path: "\(repo.lastPathComponent)-origin.git", directoryHint: .isDirectory)
}

func hostGit(_ args: [String], in directory: URL) async throws {
    let output = await HostGit.run(args, in: directory)
    guard output.outcome.isSuccess else { throw ContractError.failed("harness git \(args.joined(separator: " ")): \(HostGit.message(output))") }
}

func makeFixture(_ scenario: String, at dest: URL) async throws -> URL {
    let request = ProcessRequest(executable: "/bin/bash", arguments: [fixtureScript.path, dest.path, scenario])
    let output = await ProcessRunner.shared.startBuffered(request).wait(timeout: 120)
    guard output.outcome.isSuccess else { throw ContractError.failed("fixture \(scenario): \(output.stderrText)") }
    return dest.appending(path: scenario, directoryHint: .isDirectory)
}

func run(_ c: ContractCase, _ backend: any GitContractBackend) async -> CaseResult {
    if let step = c.deferredTo { return CaseResult(status: "deferred", detail: "transport is exercised in steps \(step)") }
    // Every backend gets its copy at the same path, because remote URLs and .gitmodules record
    // absolute paths. It moves to <backend>/<case> afterwards for --keep.
    let current = workDir.appending(path: "current", directoryHint: .isDirectory)
    try? FileManager.default.removeItem(at: current)
    defer {
        let kept = workDir.appending(path: "\(backend.name)/\(c.id)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.moveItem(at: current, to: kept)
    }
    let repo: URL
    do { repo = try await makeFixture(c.scenario, at: current) } catch {
        return CaseResult(status: "fail", detail: "\(error)")
    }
    let before = await Observer.state(repo)
    let indexBefore = await Observer.indexFileDigest(repo)
    let limitations = await backend.limitations(repo)
    let optional = c.feature != nil

    switch c.action {
    case .read(let kind):
        do {
            return CaseResult(status: "pass", value: try await backend.read(kind, repo))
        } catch ContractError.notImplemented(let message) {
            return CaseResult(status: "missing", detail: message)
        } catch ContractError.refused(let message) {
            return CaseResult(status: optional ? "unsupported" : "fail", detail: message)
        } catch {
            let reported = optional && !limitations.isEmpty
            return CaseResult(status: reported ? "unsupported" : "fail",
                              detail: reported ? "\(limitations.joined(separator: "; ")) — \(error)" : "\(error)")
        }

    case .write(let op):
        var value: [String] = []
        var failure: ContractError?
        do { value = try await performAll(op, backend, repo) } catch let error as ContractError { failure = error } catch {
            failure = .failed("\(error)")
        }
        let after = await Observer.state(repo)
        let unchanged = sameLines(before, after)
        var problems: [String] = []
        switch failure {
        case .notImplemented(let message):
            // Earlier steps of a sequence may have written; the backend itself declined this one.
            return CaseResult(status: "missing", detail: message)
        case .refused(let message):
            if !unchanged { return CaseResult(status: "fail", detail: "refused (\(message)) after changing the repository") }
            if optional { return CaseResult(status: "unsupported", detail: message) }
            if c.expect == .succeeds { return CaseResult(status: "fail", detail: "refused a required operation: \(message)") }
        case .failed(let message):
            if c.expect == .succeeds {
                if optional && !limitations.isEmpty && unchanged {
                    return CaseResult(status: "unsupported", detail: "\(limitations.joined(separator: "; ")) — \(message)")
                }
                problems.append(message)
            }
            if !unchanged { problems.append("failed but changed the repository: \(diffSummary(before, after))") }
        case nil:
            if c.expect == .fails { problems.append("succeeded but must fail") }
        }
        if let fsck = after.first(where: { $0.hasPrefix("fsck ") }), fsck != "fsck ok" { problems.append(fsck) }
        let newLocks = after.filter { $0.hasPrefix("lock ") && !before.contains($0) }
        if !newLocks.isEmpty { problems.append("left \(newLocks.joined(separator: ", "))") }
        if op.isSnapshot, failure == nil {
            let indexLines = { (lines: [String]) in lines.filter { $0.hasPrefix("index ") || $0.hasPrefix("HEAD ") } }
            if !sameLines(indexLines(before), indexLines(after)) { problems.append("snapshot changed the index entries or HEAD") }
            if await Observer.indexFileDigest(repo) != indexBefore { problems.append("snapshot rewrote the live index file") }
        }
        let detail = failure.map { "failed as expected: \($0)" } ?? ""
        return problems.isEmpty
            ? CaseResult(status: "pass", detail: detail, value: value, state: after)
            : CaseResult(status: "fail", detail: problems.joined(separator: "; "), value: value, state: after)
    }
}

func diffSummary(_ expected: [String], _ actual: [String]) -> String {
    let missing = expected.filter { line in !actual.contains { $0.utf8.elementsEqual(line.utf8) } }
    let extra = actual.filter { line in !expected.contains { $0.utf8.elementsEqual(line.utf8) } }
    let parts = missing.prefix(6).map { "- \($0)" } + extra.prefix(6).map { "+ \($0)" }
    return parts.isEmpty ? "same lines in a different order" : parts.joined(separator: " | ")
}

/// Fixture paths appear in remote URLs and messages; `<work>` keeps the reference portable.
func portable(_ result: CaseResult) -> CaseResult {
    let strip = { (text: String) in text.replacingOccurrences(of: workDir.path, with: "<work>") }
    return CaseResult(status: result.status, detail: strip(result.detail), value: result.value?.map(strip), state: result.state?.map(strip))
}

var report = Report(gitVersion: gitVersion, backends: backends.map(\.name), cases: [:])
for c in cases {
    var results: [String: CaseResult] = [:]
    for backend in backends { results[backend.name] = portable(await run(c, backend)) }
    // Compare each other backend with host Git when both met the case.
    if let host = results["host"], host.status == "pass" {
        for backend in backends where backend.name != "host" {
            guard var other = results[backend.name], other.status == "pass" else { continue }
            let value = sameLines(host.value ?? [], other.value ?? [])
            let state = sameLines(host.state ?? [], other.state ?? [])
            if !value || !state {
                other.status = "differs"
                other.detail = (value ? "" : "value: \(diffSummary(host.value ?? [], other.value ?? [])) ")
                    + (state ? "" : "state: \(diffSummary(host.state ?? [], other.state ?? []))")
                results[backend.name] = other
            }
        }
    }
    report.cases[c.id] = results
    let columns = backends.map { (results[$0.name]?.status ?? "-").padding(toLength: 12, withPad: " ", startingAt: 0) }
    print(c.id.padding(toLength: 36, withPad: " ", startingAt: 0) + (c.feature ?? "required").padding(toLength: 12, withPad: " ", startingAt: 0)
          + columns.joined())
}

print("")
for backend in backends {
    print("== \(backend.name)")
    for (title, statuses) in [("Missing required", ["missing"]), ("Unsupported optional (reported, nothing written)", ["unsupported"]),
                              ("Failures", ["fail", "differs"]), ("Deferred", ["deferred"])] {
        let hits = cases.compactMap { c -> String? in
            guard let result = report.cases[c.id]?[backend.name], statuses.contains(result.status) else { return nil }
            if result.status == "missing", c.feature != nil { return nil }
            return "  \(c.id)\(c.feature.map { " [\($0)]" } ?? ""): \(result.detail.prefix(400))"
        }
        if !hits.isEmpty { print("\(title):\n" + hits.joined(separator: "\n")) }
    }
    let optionalMissing = cases.filter { $0.feature != nil && report.cases[$0.id]?[backend.name]?.status == "missing" }
    if !optionalMissing.isEmpty { print("Optional not implemented: " + optionalMissing.map(\.id).joined(separator: ", ")) }
}

let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
try encoder.encode(report).write(to: outputDir.appending(path: "results.json"))

let hostResults = report.cases.compactMapValues { $0["host"] }
if record {
    try FileManager.default.createDirectory(at: referenceFile.deletingLastPathComponent(), withIntermediateDirectories: true)
    var reference = (try? JSONDecoder().decode(Reference.self, from: Data(contentsOf: referenceFile))) ?? Reference(gitVersion: gitVersion, cases: [:])
    reference.gitVersion = gitVersion
    reference.cases.merge(hostResults) { $1 }
    reference.cases = reference.cases.filter { id, _ in contractCases.contains { $0.id == id } }
    try encoder.encode(reference).write(to: referenceFile)
    print("\nRecorded \(hostResults.count) host results in \(referenceFile.path)")
} else if let reference = try? JSONDecoder().decode(Reference.self, from: Data(contentsOf: referenceFile)) {
    let drifted = hostResults.filter { id, result in reference.cases[id].map { $0.status != result.status
        || !sameLines($0.value ?? [], result.value ?? []) || !sameLines($0.state ?? [], result.state ?? []) } ?? true }
    print(drifted.isEmpty ? "\nHost results match the recorded reference (\(reference.gitVersion))."
          : "\nHost results differ from the reference (\(reference.gitVersion)) in: \(drifted.keys.sorted().joined(separator: ", "))")
}
if !keep { try? FileManager.default.removeItem(at: workDir) }

let failed = report.cases.values.contains { $0.values.contains { ["fail", "differs"].contains($0.status) } }
print("\nResults: \(outputDir.appending(path: "results.json").path)")
exit(failed ? 1 : 0)
