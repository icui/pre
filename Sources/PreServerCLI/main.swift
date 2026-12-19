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

// pre-server serve | bridge | version
// No options: the runtime location comes from the account alone, so neither a repository,
// the working directory nor $HOME can redirect the socket.

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("pre-server: \(message)\n".utf8))
    exit(code)
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count == 1 else { fail("usage: pre-server serve|bridge|version", code: 64) }

func runtime() -> (home: String, directory: RuntimeDirectory) {
    do {
        let home = try RuntimeDirectory.accountHome()
        return (home, try RuntimeDirectory.prepare(home: home))
    } catch { fail(String(describing: error)) }
}

switch arguments[0] {
case "version":
    print("\(ServerProtocol.serverVersion) protocol \(ServerProtocol.version)")
case "serve":
    signal(SIGPIPE, SIG_IGN)
    signal(SIGHUP, SIG_IGN)
    let (home, directory) = runtime()
    let started = MainActor.assumeIsolated {
        do {
            return try ServerOwner.start(runtime: directory, home: home) {
                FileHandle.standardError.write(Data("pre-server: \($0)\n".utf8))
            }
        } catch { fail(String(describing: error)) }
    }
    guard let owner = started else { fail("already running", code: 0) }
    withExtendedLifetime(owner) { dispatchMain() }
case "bridge":
    let (_, directory) = runtime()
    guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath().path else {
        fail("cannot locate own executable")
    }
    do { ServerBridge.pump(try ServerBridge.connect(runtime: directory, starting: executable)) }
    catch { fail(String(describing: error)) }
default:
    fail("usage: pre-server serve|bridge|version", code: 64)
}
