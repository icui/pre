import CryptoKit
import Darwin
import Foundation
import PreGit
import PreHostClient
import PreSSH

// Runs one embedded Git operation over the embedded SSH client, for scripts/verify-git-ssh.sh.
//   key <seed-file>                                  makes a key and prints its public line
//   clone|push|refs <seed-file> <known-hosts> <url> <folder> [--cancel <MB received>] [--timeout <s>]
//   paced <seed-file> <known-hosts> <user@host:port> <MB>
//                                                    reads that much output, starting 5 s late
// Prints the time, the peak memory and the outcome; exits 1 when the operation failed.

let arguments = Array(CommandLine.arguments.dropFirst())
func value(_ flag: String) -> Double? {
    arguments.firstIndex(of: flag).flatMap { $0 + 1 < arguments.count ? Double(arguments[$0 + 1]) : nil }
}
let seed = URL(fileURLWithPath: arguments[1])
if arguments[0] == "key" {
    let key = Curve25519.Signing.PrivateKey()
    guard FileManager.default.createFile(atPath: seed.path, contents: key.rawRepresentation, attributes: [.posixPermissions: 0o600]) else { exit(2) }
    print(SSHClientKey(key).publicKeyLine)
    exit(0)
}
let access = GitSSHAccess(key: SSHClientKey(try Curve25519.Signing.PrivateKey(rawRepresentation: Data(contentsOf: seed))),
                          trustedKeys: KnownHostsFile(url: URL(fileURLWithPath: arguments[2])),
                          timeout: .seconds(Int(value("--timeout") ?? 60)))
let (operation, url, folder) = (arguments[0], arguments[3], URL(fileURLWithPath: arguments[4]))
let started = ContinuousClock.now
nonisolated(unsafe) var cancelledAt: ContinuousClock.Instant?
if let limit = value("--cancel") {
    DispatchQueue.global().async {
        while access.receivedBytes < Int(limit) << 20 { usleep(20_000) }
        cancelledAt = .now
        access.cancel()
    }
}
/// Memory iOS would count against the app (mapped pack files excluded), now or at its peak.
func footprint(peak: Bool) -> Int {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    _ = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return (peak ? Int(info.ledger_phys_footprint_peak) : Int(info.phys_footprint)) >> 20
}
let transport = GitTransportCallbacks()
transport.ssh = access
var failed = false
var outcome = "ok"
do {
    switch operation {
    case "clone": _ = try GitRepository.clone(url, to: folder, transport: transport)
    case "paced":
        let parts = url.split(whereSeparator: { "@:".contains($0) }).map(String.init)
        let total = Int(arguments[4])! << 20
        let stream = SSHCommandStream(EmbeddedSSHDestination(
            user: parts[0], host: parts[1], port: Int(parts[2])!, key: SSHClientKey(try Curve25519.Signing.PrivateKey(rawRepresentation: Data(contentsOf: seed))),
            trustedKeys: KnownHostsFile(url: URL(fileURLWithPath: arguments[2]))), command: "head -c \(total) /dev/zero")
        try stream.open()
        sleep(5)
        let waiting = footprint(peak: false)
        var count = 0
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 65536, alignment: 1)
        while case let read = try stream.read(into: buffer), read > 0 { count += read }
        outcome = "\(count == total ? "complete" : "INCOMPLETE \(count)"), \(waiting) MB in use while not reading"
    case "push": outcome = "\(try GitRepository.open(at: folder).push(force: false, transport: transport))"
    default: outcome = "\(try GitRepository.listRemote(url, transport: transport).count) refs"
    }
} catch {
    failed = true
    outcome = "\(error)" + (access.failure.map { " · \($0)" } ?? "")
}
let elapsed = ContinuousClock.now - started
let late = cancelledAt.map { " · returned \(ContinuousClock.now - $0) after cancel" } ?? ""
print("\(operation): \(outcome) · \(elapsed.formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 2)))) · peak \(footprint(peak: true)) MB · received \(access.receivedBytes >> 20) MB\(late)")
exit(failed ? 1 : 0)
