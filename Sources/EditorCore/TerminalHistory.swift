import Foundation
import PreCore

public struct TerminalHistory: Codable, Equatable, Identifiable, Sendable {
    public static let idPrefix = "terminal-history:"
    public let id: String
    public var title: String
    public let command: String?
    public let shell: String
    public let directory: URL
    public let started: Date
    public let closed: Date
    public let exitCode: Int32?
    public let output: String
    public let hostID: UUID?
    public let hostName: String?
    public let hostPlace: HostPlace?
    public let hostWorktree: ChosenWorktree?

    public init(id: String = TerminalHistory.idPrefix + UUID().uuidString, title: String, command: String?, shell: String, directory: URL, started: Date,
                closed: Date = Date(), exitCode: Int32?, buffer: Data,
                hostID: UUID? = nil, hostName: String? = nil, hostPlace: HostPlace? = nil, hostWorktree: ChosenWorktree? = nil) {
        self.id = id
        self.title = title
        self.command = command
        self.shell = shell
        self.directory = directory
        self.started = started
        self.closed = closed
        self.exitCode = exitCode
        let tail = buffer.suffix(64 * 1024).drop(while: { $0 & 0xc0 == 0x80 })
        output = String(decoding: tail, as: UTF8.self)
        self.hostID = hostID
        self.hostName = hostName
        self.hostPlace = hostPlace
        self.hostWorktree = hostWorktree
    }

    public var entry: SmartEntry {
        SmartEntry(id: id, kind: .terminal, title: title,
                   detail: "History · " + closed.formatted(), badge: exitCode.map { .exited(code: $0) })
    }

    /// The last few commands typed in a closed shell, recovered from its transcript.
    /// The last non-empty line is the idle prompt. An earlier line is a command when it starts with
    /// that prompt's first word and contains the prompt's last word ("%", "$", "❯") after it, so
    /// prompts that show a changing directory still match while program output does not.
    public var shellCommands: [String] {
        let lines = output.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let promptWords = lines.last?.split(separator: " ", omittingEmptySubsequences: true) ?? []
        guard let head = promptWords.first.map(String.init), let tail = promptWords.last.map(String.init) else { return [] }
        let commands = lines.dropLast().compactMap { line -> String? in
            guard line.hasPrefix(head + " ") else { return nil }
            let rest = line.dropFirst(head.count)
            let command: Substring
            if promptWords.count == 1 {
                command = rest
            } else if let marker = rest.range(of: " " + tail + " ") {
                command = rest[marker.upperBound...]
            } else {
                return nil
            }
            let trimmed = command.trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty ? nil : String(trimmed.prefix(240))
        }
        return Array(commands.suffix(5))
    }

    public static func load(main: URL) throws -> [Self] {
        let url = PreFolder.url(main: main).appending(path: "terminal-history.json")
        do { return try JSONDecoder().decode([Self].self, from: Data(contentsOf: url)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
    }

    public static func update(main: URL, adding record: Self? = nil, removing removedID: String? = nil, titles: [String: String] = [:], limit: Int, keepOutOfGit: Bool) throws -> [Self] {
        let existing = try load(main: main)
        var retained = Array(((record.map { [$0] } ?? []) + existing.filter { $0.id != removedID }).prefix(max(0, limit)))
        for i in retained.indices {
            if let title = titles[retained[i].id] { retained[i].title = title }
        }
        if retained != existing {
            let folder = try PreFolder.prepare(main: main, keepOutOfGit: keepOutOfGit)
            try JSONEncoder().encode(retained).write(to: folder.appending(path: "terminal-history.json"), options: .atomic)
        }
        return retained
    }
}
