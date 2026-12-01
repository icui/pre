import Foundation

public struct TerminalHistory: Codable, Equatable, Identifiable, Sendable {
    public static let idPrefix = "terminal-history:"
    public let id: String
    public let title: String
    public let command: String?
    public let shell: String
    public let directory: URL
    public let started: Date
    public let closed: Date
    public let exitCode: Int32?
    public let output: String

    public init(title: String, command: String?, shell: String, directory: URL, started: Date,
                closed: Date = Date(), exitCode: Int32?, buffer: Data) {
        id = Self.idPrefix + UUID().uuidString
        self.title = title
        self.command = command
        self.shell = shell
        self.directory = directory
        self.started = started
        self.closed = closed
        self.exitCode = exitCode
        let tail = buffer.suffix(64 * 1024).drop(while: { $0 & 0xc0 == 0x80 })
        output = String(decoding: tail, as: UTF8.self)
    }

    public var entry: SmartEntry {
        SmartEntry(id: id, kind: .terminal, title: title,
                   detail: "History · " + closed.formatted(), badge: exitCode.map { .exited(code: $0) })
    }

    public static func load(main: URL) throws -> [Self] {
        let url = PreFolder.url(main: main).appending(path: "terminal-history.json")
        do { return try JSONDecoder().decode([Self].self, from: Data(contentsOf: url)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
    }

    public static func update(main: URL, adding record: Self? = nil, limit: Int, keepOutOfGit: Bool) throws -> [Self] {
        let existing = try load(main: main)
        let retained = Array(((record.map { [$0] } ?? []) + existing).prefix(max(0, limit)))
        if retained != existing {
            let folder = try PreFolder.prepare(main: main, keepOutOfGit: keepOutOfGit)
            try JSONEncoder().encode(retained).write(to: folder.appending(path: "terminal-history.json"), options: .atomic)
        }
        return retained
    }
}
