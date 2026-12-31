@testable import EditorCore
import Foundation

extension SSHDestination {
    /// A known-hosts file for this Mac made from its own `/etc/ssh` host keys, which is how a
    /// localhost connection verifies the server without trusting the first answer.
    static func writeLocalhostKnownHosts(to url: URL, keysIn folder: URL = URL(fileURLWithPath: "/etc/ssh")) throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasPrefix("ssh_host_") && $0.hasSuffix("_key.pub") }.sorted()
        let lines = try names.map { name -> String in
            let fields = try String(contentsOf: folder.appending(path: name), encoding: .utf8).split(separator: " ")
            guard fields.count >= 2 else { throw HostConnectionError.closed("unreadable host key \(name)") }
            return "localhost,127.0.0.1,::1 \(fields[0]) \(fields[1])"
        }
        guard !lines.isEmpty else { throw HostConnectionError.closed("no host keys in \(folder.path)") }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url, options: .atomic)
    }
}
