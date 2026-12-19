import Darwin
import Foundation
import PreExecution
@testable import PreServer
import Testing

/// Runtime-directory safety and owner authorization, against real directories and sockets.
@MainActor
@Suite struct PreServerTests {
    private func scratch() throws -> String {
        // Resolve /var → /private/var so ownership checks see the real directory.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ps-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url.resolvingSymlinksInPath().path
    }

    @Test func runtimeDirectoryChecks() throws {
        let home = try scratch()
        defer { try? FileManager.default.removeItem(atPath: home) }

        let runtime = try RuntimeDirectory.prepare(home: home)
        #expect(runtime.path == home + "/.pre/server/runtime")
        var info = stat()
        #expect(stat(runtime.path, &info) == 0 && info.st_mode & 0o777 == 0o700)

        // Loosened permissions are refused, not repaired.
        chmod(runtime.path, 0o750)
        #expect(throws: RuntimeDirectoryError.self) { try RuntimeDirectory.prepare(home: home) }
        chmod(runtime.path, 0o700)

        // Another account's directory (simulated by expecting a different uid).
        #expect(throws: RuntimeDirectoryError.self) { try RuntimeDirectory.prepare(home: home, uid: getuid() + 1) }

        // A symlink planted at any level is not followed.
        let elsewhere = try scratch()
        defer { try? FileManager.default.removeItem(atPath: elsewhere) }
        try FileManager.default.removeItem(atPath: home + "/.pre/server")
        try FileManager.default.createSymbolicLink(atPath: home + "/.pre/server", withDestinationPath: elsewhere)
        #expect(throws: RuntimeDirectoryError.unsafe(home + "/.pre/server", reason: "not a real directory")) {
            try RuntimeDirectory.prepare(home: home)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere).isEmpty)
    }

    @Test func longHomeUsesShortPrivateDirectory() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let home = root + "/" + String(repeating: "h", count: 90)
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: false)
        let base = try scratch()
        defer { try? FileManager.default.removeItem(atPath: base) }

        let runtime = try RuntimeDirectory.prepare(home: home, fallbackBase: base)
        #expect(runtime.path.hasPrefix(base + "/pre-\(getuid())-"))
        #expect(runtime.socketPath.utf8.count <= RuntimeDirectory.maxSocketPathLength)
        #expect(try RuntimeDirectory.prepare(home: home, fallbackBase: base) == runtime)
        // The default macOS base is the account's private temporary directory.
        let defaultRuntime = try RuntimeDirectory.prepare(home: home)
        defer { try? FileManager.default.removeItem(atPath: defaultRuntime.path) }
        #expect(!defaultRuntime.path.hasPrefix(home))

        // The owner binds and serves there.
        let owner = try #require(try ServerOwner.start(runtime: runtime, workingDirectory: home))
        defer { owner.shutdown() }
        #expect(try ServerOwner.start(runtime: runtime, workingDirectory: home) == nil)
        let client = try Client(runtime)
        let hello = try await client.call(.hello(protocolVersion: ServerProtocol.version, workspace: .init()))
        #expect(hello == .hello(info: owner.info))
    }

    @Test func rejectsOtherAccountsAndForeignRuns() async throws {
        let home = try scratch()
        defer { try? FileManager.default.removeItem(atPath: home) }
        let runtime = try RuntimeDirectory.prepare(home: home)

        // Expecting another uid, the owner drops this test's connection before replying.
        let strict = try #require(try ServerOwner.start(runtime: runtime, workingDirectory: home, expectedUID: getuid() + 1))
        let refused = try Client(runtime)
        #expect(try await refused.call(.hello(protocolVersion: 1, workspace: .init())) == nil)
        strict.shutdown()

        let owner = try #require(try ServerOwner.start(runtime: runtime, workingDirectory: home))
        defer { owner.shutdown() }
        let mine = Identity<Workspace>(), theirs = Identity<Workspace>()
        let tree = Worktree(workspace: mine, host: .init())

        let first = try Client(runtime)
        #expect(try await first.call(.runs) == .failure(reason: .helloRequired))
        _ = try await first.call(.hello(protocolVersion: 1, workspace: mine))
        #expect(try await first.call(.start(worktree: Worktree(workspace: theirs, host: .init()), argv: ["/bin/echo"]))
                == .failure(reason: .wrongWorkspace))
        guard case .run(let started)? = try await first.call(.start(worktree: tree, argv: ["/bin/sleep", "5"])) else {
            Issue.record("start failed"); return
        }
        let id = started.run.id
        first.close()

        // Another workspace sees nothing and cannot address the run.
        let other = try Client(runtime)
        _ = try await other.call(.hello(protocolVersion: 1, workspace: theirs))
        #expect(try await other.call(.runs) == .runs(list: []))
        #expect(try await other.call(.stop(run: id)) == .failure(reason: .unknownRun(run: id)))
        #expect(try await other.call(.attach(run: id)) == .failure(reason: .unknownRun(run: id)))

        // The run outlived the first connection and is still running for its own workspace.
        let again = try Client(runtime)
        _ = try await again.call(.hello(protocolVersion: 1, workspace: mine))
        #expect(try await again.call(.runs) == .runs(list: [RunInfo(run: started.run, outcome: nil)]))
        #expect(try await again.call(.stop(run: id)) == .ok)
    }
}

extension PreServerTests {
    @Test func attachmentsShareARunAndSlowReadersAreDropped() async throws {
        let home = try scratch()
        defer { try? FileManager.default.removeItem(atPath: home) }
        let runtime = try RuntimeDirectory.prepare(home: home)
        let owner = try #require(try ServerOwner.start(runtime: runtime, workingDirectory: home))
        defer { owner.shutdown() }
        let workspace = Identity<Workspace>()
        let tree = Worktree(workspace: workspace, host: .init())
        func client() async throws -> Client {
            let client = try Client(runtime)
            _ = try await client.call(.hello(protocolVersion: 1, workspace: workspace))
            return client
        }

        // Two attachments both stream; closing one leaves the other with completion.
        let a = try await client(), b = try await client()
        guard case .run(let started)? = try await a.call(.start(worktree: tree, argv: ["/bin/sh", "-c", "sleep 0.5; echo end"])) else {
            Issue.record("start failed"); return
        }
        let id = started.run.id
        _ = try await a.call(.attach(run: id))
        _ = try await b.call(.attach(run: id))
        #expect(try await b.call(.attach(run: id)) == .failure(reason: .alreadyAttached(run: id)))
        b.close()
        #expect(await a.readUntilFinished(id) == [.output(.stdout, Data("end\n".utf8)), .finished(.exited(0))])

        // A client that never reads is cut off once its queue passes the limit.
        let slow = try await client()
        guard case .run(let loud)? = try await slow.call(.start(worktree: tree, argv: ["/bin/sh", "-c", "sleep 0.2; head -c 30000000 /dev/zero"])) else {
            Issue.record("start failed"); return
        }
        _ = try await slow.call(.attach(run: loud.run.id))
        try await Task.sleep(for: .seconds(2))
        #expect(await slow.drainsToEnd())
    }
}

/// Blocking line client on a background thread, with a receive timeout so a dropped
/// connection reads as `nil` instead of hanging.
private final class Client: @unchecked Sendable {
    private let fd: Int32
    private var buffer = Data()
    private var nextID = 0

    init(_ runtime: RuntimeDirectory) throws {
        fd = try UnixSocket.connected(to: runtime.socketPath)
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    func close() { Darwin.close(fd) }

    /// Live events for `run` up to its completion, or what arrived before the connection ended.
    func readUntilFinished(_ run: ProcessRunID) async -> [ExecutionEvent] {
        await Task.detached { [self] in
            var events: [ExecutionEvent] = []
            while true {
                for data in LineCodec.takeLines(&buffer) {
                    guard case .event(run, let event)? = try? JSONDecoder().decode(ServerMessage.self, from: data) else { continue }
                    events.append(event)
                    if case .finished = event { return events }
                }
                var chunk = [UInt8](repeating: 0, count: 4096)
                let count = read(fd, &chunk, chunk.count)
                guard count > 0 else { return events }
                buffer.append(contentsOf: chunk[0..<count])
            }
        }.value
    }

    /// True when the owner closed the connection (end of stream), false on a read timeout.
    func drainsToEnd() async -> Bool {
        await Task.detached { [self] in
            var chunk = [UInt8](repeating: 0, count: 65536)
            while true {
                let count = read(fd, &chunk, chunk.count)
                if count == 0 { return true }
                if count < 0 { return errno == ECONNRESET }
            }
        }.value
    }

    func call(_ op: ServerRequest.Operation) async throws -> ServerMessage.Reply? {
        nextID += 1
        let id = nextID
        let line = try LineCodec.encode(ServerRequest(id: id, op: op))
        return await Task.detached { [self] in
            guard UnixSocket.writeAll(fd, line) else { return nil }
            while true {
                for data in LineCodec.takeLines(&buffer) {
                    if case .reply(id, let reply)? = try? JSONDecoder().decode(ServerMessage.self, from: data) { return reply }
                }
                var chunk = [UInt8](repeating: 0, count: 4096)
                let count = read(fd, &chunk, chunk.count)
                guard count > 0 else { return nil }
                buffer.append(contentsOf: chunk[0..<count])
            }
        }.value
    }
}
