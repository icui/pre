#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import PreCore
import PreServer

// pre-server serve | bridge | mcp | version, and the worktree commands (`WorktreeCommands`)
// The service entry points take no options: the runtime location comes from the account alone, so neither a repository,
// the working directory nor $HOME can redirect the socket. All three entry points run from the
// same installation (`Installation`), and bridge and mcp reach only an owner of that release.

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("pre-server: \(message)\n".utf8))
    exit(code)
}

let usage = "usage: pre-server serve|bridge|mcp|version\n" + WorktreeCommands.usage
let arguments = Array(CommandLine.arguments.dropFirst())
if let name = arguments.first, WorktreeCommands.names.contains(name) {
    do {
        let commands = WorktreeCommands(home: try RuntimeDirectory.accountHome()) { print($0) } error: {
            FileHandle.standardError.write(Data(($0 + "\n").utf8))
        }
        // A task, not a top-level `await`, which would make every entry point run asynchronously.
        Task { exit(await commands.run(arguments)) }
        dispatchMain()
    } catch { fail(String(describing: error)) }
}
guard arguments.count == 1 else { fail(usage, code: 64) }

struct Context {
    let home: String
    let runtime: RuntimeDirectory
    let executable: String
    let release: String
}

func context() -> Context {
    do {
        let home = try RuntimeDirectory.accountHome()
        let executable = try Installation.executable()
        let release = try Installation.release(executable: executable, home: home)
        return Context(home: home, runtime: try RuntimeDirectory.prepare(home: home), executable: executable, release: release)
    } catch { fail(String(describing: error)) }
}


/// Remote MCP for agents on this host. It holds a connection to the owner, so the owner counts
/// it as a session and an upgrade waits for it. Tools arrive with steps 15 and 27.
struct RemoteTools: MCPToolProvider {
    var instructions: String { "Pre Server on this host. No workspace tools are shared with this session yet." }
    var tools: [[String: Any]] { [] }
    func call(_ name: String, arguments: [String: Any]) -> (String, Bool) { ("Unknown tool \(name).", true) }
}

switch arguments[0] {
case "version":
    print("\(ServerProtocol.serverVersion) protocol \(ServerProtocol.version) bootstrap \(ServerBootstrap.contract)")
case "serve":
    signal(SIGPIPE, SIG_IGN)
    signal(SIGHUP, SIG_IGN)
    let context = context()
    let started = MainActor.assumeIsolated {
        do {
            let owner = try ServerOwner.start(runtime: context.runtime, home: context.home, release: context.release) {
                FileHandle.standardError.write(Data("pre-server: \($0)\n".utf8))
            }
            owner?.onRetire = { exit(0) }
            return owner
        } catch { fail(String(describing: error)) }
    }
    guard let owner = started else { fail("already running", code: 0) }
    Installation.linkCurrent(home: context.home, executable: context.executable, release: context.release)
    Installation.pruneOtherReleases(home: context.home, keeping: context.release)
    withExtendedLifetime(owner) { dispatchMain() }
case "bridge":
    signal(SIGPIPE, SIG_IGN)
    let context = context()
    let (report, socket) = ServerActivation.activate(runtime: context.runtime, release: context.release,
                                                     executable: context.executable)
    // The report line comes first, so a client learns the outcome even from another release.
    if let line = try? LineCodec.encode(report) { FileHandle.standardOutput.write(line) }
    guard let socket else { exit(0) }
    ServerBridge.pump(socket)
case "mcp":
    signal(SIGPIPE, SIG_IGN)
    let context = context()
    let (report, connected) = ServerActivation.activate(runtime: context.runtime, release: context.release,
                                                        executable: context.executable)
    // Fail closed: without an owner of this release there is no MCP server.
    guard let socket = connected else { fail(ServerConnectError.activation(report)?.description ?? "no server") }
    // The launching chat supplies a per-session capability, never a plan path.
    if let raw = ProcessInfo.processInfo.environment["PRE_PLAN_SESSION"] {
        guard let token = UUID(uuidString: raw) else { fail("Invalid plan session") }
        while let line = readLine() {
            guard let message = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  message["id"] != nil else { continue }
            guard let data = ServerActivation.planRequest(token: token, line: line, on: socket) else {
                fail("The originating plan session is unavailable.")
            }
            FileHandle.standardOutput.write(data)
        }
        exit(0)
    }
    // The owner going away ends the helper.
    Thread.detachNewThread {
        var byte: UInt8 = 0
        while true {
            let count = read(socket, &byte, 1)
            if count > 0 || (count < 0 && errno == EINTR) { continue }
            fail("Pre Server closed the connection")
        }
    }
    let server = MCPStdio(serverName: "pre", serverVersion: context.release)
    while let line = readLine(strippingNewline: true) {
        if let reply = server.handle(line: line, provider: RemoteTools()) {
            FileHandle.standardOutput.write(reply)
        }
    }
default:
    fail(usage, code: 64)
}
