#if os(iOS)
import EditorCore
import Foundation
import PreCore
import PreHostClient
import PreHostUI
#if canImport(PreGit)
import PreGit
#endif

/// `-PreiPadTerminalProbe YES` (simulator checks only, see docs/TEMPORARY.md), driven by
/// scripts/verify-ipad-terminal.sh: runs the commands the script leaves in
/// `Library/Application Support/HostProbe/terminal-command.txt` through the same model calls as
/// the buttons (`send <host> <user> <port>`, `options`, `hide`, `close`, `end` to confirm, `interrupt`,
/// or `type <text>`), and writes
/// what the terminals show to `terminal.json` twice a second.
@MainActor
enum TerminalProbe {
    struct Status: Encodable {
        struct Terminal: Encodable {
            var state: String, foreground: String?, directory: String?, notice: String?, text: String
        }
        var terminals: [Terminal]
        var listed: Int
        var shown: String?
        var problem: String?
        /// The question on screen about ending a terminal.
        var alert: String?
    }

    static func runIfRequested(_ model: IPadModel, _ hosts: HostsModel) {
        guard UserDefaults.standard.bool(forKey: "PreiPadTerminalProbe") else { return }
        let command = HostProbe.folder.appending(path: "terminal-command.txt")
        Task { @MainActor in
            var problem: String?
            while true {
                if let text = try? String(contentsOf: command, encoding: .utf8) {
                    try? FileManager.default.removeItem(at: command)
                    do { try await perform(text.trimmingCharacters(in: .newlines), model, hosts) } catch { problem = "\(error)" }
                }
                let terminals = model.hostTerminals.values.map { terminal in
                    Status.Terminal(state: "\(terminal.remote.state)", foreground: terminal.remote.terminal?.foreground,
                                    directory: terminal.remote.terminal?.directory, notice: terminal.remote.notice,
                                    text: String(decoding: terminal.view.getTerminal().getBufferAsData(), as: UTF8.self)
                                        .trimmingCharacters(in: .whitespacesAndNewlines))
                }
                let status = Status(terminals: terminals, listed: model.terminals.sessions.count, shown: model.area.activeEntry,
                                    problem: problem ?? model.message, alert: model.terminalAlert?.title)
                try? JSONEncoder().encode(status).write(to: HostProbe.folder.appending(path: "terminal.json"), options: .atomic)
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private static func perform(_ command: String, _ model: IPadModel, _ hosts: HostsModel) async throws {
        let words = command.split(separator: " ", maxSplits: 1).map(String.init)
        switch words.first {
        case "send":
            #if canImport(PreGit)
            let parts = words[1].split(separator: " ").map(String.init)
            let host = ExecutionHostProfile(name: "probe", address: .device(user: parts[1], host: parts[0], port: Int(parts[2]) ?? 22))
            for old in hosts.list.hosts { hosts.remove(old.id) }
            hosts.add(host)
            try hosts.backend.trust(await hosts.backend.fetchHostKey(host))
            guard let root = model.workspace?.root else { return }
            if !model.hasGitDirectory { try EmbeddedGitTransfer.initialize(root) }
            model.chooseRunHost(host.id)
            model.newHostTerminal(on: host)
            for _ in 0..<200 where model.hostSync?.review == nil { try await Task.sleep(for: .milliseconds(100)) }
            guard let review = model.hostSync?.review, case .approve(let preview, _) = review.kind else { return }
            review.selected = Set(preview.untracked)
            review.folder = review.asksForLocation ? "~" : "~/pre-ipad-probe"
            review.folderName = "pre-ipad-probe"
            review.finish(true)
            #endif
        case "type":
            model.hostTerminals.values.first?.remote.send(Data((words[1] + "\n").utf8))
        case "interrupt": model.hostTerminals.values.first?.remote.send(Data([3]))
        case "options": model.showTerminalOptions()
        case "hide": if let id = model.terminals.sessions.first?.id { model.removeFromLayout(id) }
        case "end":
            guard case .busy(let id, _, _) = model.terminalAlert else { return }
            model.terminalAlert = nil
            model.closeHostTerminal(id, confirmed: true)
        case "close": if let id = model.terminals.sessions.first?.id { model.closeEntry(id) }
        default: break
        }
    }
}
#endif
