#if os(iOS)
import EditorCore
import Foundation
import PreCore
import PreHostClient
import PreSSH

/// `-PreiPadHostProbe key|run` (simulator checks only, see docs/TEMPORARY.md), driven by
/// scripts/verify-ipad-ssh.sh. `key` writes this iPad's public key to
/// `Library/Application Support/HostProbe/device_key.pub` for the script to authorize on the test
/// hosts. `run` reads `HostProbe/config.json` (hosts, a host for the refused-port check and a
/// variant server build for sharing and upgrading), runs `EmbeddedHostChecks` with the device key
/// and writes `HostProbe/result.json`.
@MainActor
enum HostProbe {
    struct Config: Decodable {
        var hosts: [EmbeddedHostChecks.Host]
        var refusedHost: String
        var user: String
    }

    static var folder: URL { .applicationSupportDirectory.appending(path: "HostProbe", directoryHint: .isDirectory) }

    static func runIfRequested() {
        guard let mode = UserDefaults.standard.string(forKey: "PreiPadHostProbe") else { return }
        Task { @MainActor in
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let key = try DeviceSSHKey.loadOrCreate()
                switch mode {
                case "key":
                    try Data((key.publicKeyLine + "\n").utf8).write(to: folder.appending(path: "device_key.pub"))
                case "run":
                    try await run(key)
                default:
                    break
                }
            } catch {
                try? Data("{\"error\": \"\(error)\"}".utf8).write(to: folder.appending(path: "result.json"))
            }
        }
    }

    private static func run(_ key: SSHClientKey) async throws {
        let result = folder.appending(path: "result.json")
        try? FileManager.default.removeItem(at: result)
        let config = try JSONDecoder().decode(Config.self, from: Data(contentsOf: folder.appending(path: "config.json")))
        let artifacts = try ServerArtifacts.bundled()
        let variant = try ServerArtifacts(folder: folder.appending(path: "variant"))
        let scratch = folder.appending(path: "scratch")
        let log: (String) -> Void = { NSLog("[HostProbe] %@", $0) }
        var reports: [EmbeddedHostChecks.Report] = []
        for host in config.hosts {
            reports.append(await EmbeddedHostChecks.run(host, key: key, artifacts: artifacts, variant: variant, scratch: scratch, log: log))
        }
        reports.append(await EmbeddedHostChecks.network(user: config.user, refusedHost: config.refusedHost, key: key,
                                                        artifacts: artifacts, scratch: scratch, log: log))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(reports).write(to: result)
    }
}
#endif
