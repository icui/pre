#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Dispatch
import Foundation
import PreCore

/// Host Git for Pre Server on macOS and Linux: `posix_spawn` with a fixed environment that reads
/// no system or global configuration (no filters, credential helpers or editors), allows no
/// remote protocol, never prompts and runs no hooks. Output goes through private temporary
/// files, so a large output can't fill a pipe and stall.
public enum GitProcess {
    public struct Failure: Error, LocalizedError, Equatable {
        public let message: String
        /// What Git exited with, if it ran.
        public var status: Int32?
        /// What it printed before that. Some commands answer with a failing status.
        public var output = Data()
        public var errorDescription: String? { message }
    }

    /// The host's `git`, or nil when it has none. Looked up each time, so one installed later is found.
    public static var executable: String? {
        ["/usr/bin/git", "/usr/local/bin/git", "/opt/homebrew/bin/git"].first { access($0, X_OK) == 0 }
    }

    /// A runner for `GitBaselines` and the host's project store.
    public static func runner(home: String, identity: [String: String] = [:]) -> GitRunner {
        GitRunner { directory, arguments, environment, stdin in
            try await run(arguments, in: directory, home: home, environment: identity.merging(environment) { $1 }, stdin: stdin)
        }
    }

    public static func run(_ arguments: [String], in directory: String, home: String,
                           environment: [String: String] = [:], stdin: Data? = nil) async throws -> Data {
        guard let git = executable else { throw Failure(message: "Git isn’t installed on this host. Install Git, then try again.") }
        let argv = [git, "-C", directory, "-c", "core.hooksPath=/dev/null", "--literal-pathspecs", "--no-pager"] + arguments
        var env = [
            "PATH": "/usr/bin:/bin:/usr/local/bin", "HOME": home, "LC_ALL": "C",
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_TERMINAL_PROMPT": "0",
            "GIT_ALLOW_PROTOCOL": "", "GIT_EDITOR": "true", "GIT_PAGER": "cat"
        ]
        env.merge(environment) { $1 }
        let fixed = env
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(with: Result { try spawn(argv, environment: fixed, stdin: stdin) })
            }
        }
    }

    private static func spawn(_ argv: [String], environment: [String: String], stdin: Data?) throws -> Data {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pre-gitp-\(UUID().uuidString)").path
        guard mkdir(folder, 0o700) == 0 else { throw Failure(message: "Couldn’t make a temporary folder for Git.") }
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let input = folder + "/in", output = folder + "/out", errors = folder + "/err"
        guard FileManager.default.createFile(atPath: input, contents: stdin ?? Data(), attributes: [.posixPermissions: 0o600]) else {
            throw Failure(message: "Couldn’t write Git’s input.")
        }
        #if canImport(Darwin)
        var actions: posix_spawn_file_actions_t?
        #else
        var actions = posix_spawn_file_actions_t()
        #endif
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, input, O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, output, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        posix_spawn_file_actions_addopen(&actions, 2, errors, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        let args: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
        let env: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (args + env).forEach { free($0) } }
        var pid = pid_t()
        let spawned = posix_spawn(&pid, argv[0], &actions, nil, args, env)
        guard spawned == 0 else { throw Failure(message: "Couldn’t start Git: \(String(cString: strerror(spawned)))") }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 {
            guard errno == EINTR else { throw Failure(message: "Lost track of Git: \(String(cString: strerror(errno)))") }
        }
        let stdout = (try? Data(contentsOf: URL(fileURLWithPath: output))) ?? Data()
        guard status == 0 else {
            let stderr = String(decoding: (try? Data(contentsOf: URL(fileURLWithPath: errors))) ?? Data(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let command = argv.dropFirst(7).first ?? "git"
            throw Failure(message: "git \(command): " + (stderr.isEmpty ? "exit status \(status)" : stderr), status: (status >> 8) & 0xff, output: stdout)
        }
        return stdout
    }
}
