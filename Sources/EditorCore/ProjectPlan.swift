import Foundation

/// The project's agreed plan (DESIGN.md §Planning): a goal, steps in priority order with how
/// to tell each is done, and blockers. Drafted in a Plan chat, saved to `.pre/plan.md` so a
/// reopened project shows the next step without the transcript.
///
/// File format (also what the Plan profile asks the model for, minus the status boxes):
///
///     Goal: Ship chat persistence
///
///     Steps:
///     1. [x] Save chats — Done when: a reopened window lists them
///     2. [ ] Restore drafts — Done when: the composer keeps its text
///
///     Blockers:
///     - None
public struct ProjectPlan: Equatable, Sendable {
    public struct Step: Equatable, Sendable, Identifiable {
        public enum Status: String, Sendable {
            case todo = " ", started = "~", done = "x"
        }

        public var title: String
        public var doneWhen: String
        public var status: Status

        public var id: String { title }

        public init(title: String, doneWhen: String = "", status: Status = .todo) {
            self.title = title
            self.doneWhen = doneWhen
            self.status = status
        }
    }

    public var goal: String
    public var steps: [Step]
    /// Blocked work; empty when there is none.
    public var blockers: [String]

    public init(goal: String, steps: [Step], blockers: [String] = []) {
        self.goal = goal
        self.steps = steps
        self.blockers = blockers
    }

    /// The first step that isn't done.
    public var nextStepIndex: Int? { steps.firstIndex { $0.status != .done } }

    public static func url(main: URL) -> URL {
        PreFolder.url(main: main).appending(path: "plan.md", directoryHint: .notDirectory)
    }

    // MARK: Parsing

    /// Reads a plan from a Plan chat reply or `plan.md`. Tolerates Markdown emphasis, headings,
    /// `1)` numbering, and "Done when" on the step's own line or the next. Returns nil without
    /// a goal and at least one step.
    public static func parse(_ text: String) -> ProjectPlan? {
        enum Section { case none, steps, blockers }
        var goal = ""
        var steps: [Step] = []
        var blockers: [String] = []
        var section = Section.none

        for raw in text.components(separatedBy: .newlines) {
            var line = raw.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
            while line.hasPrefix("#") { line.removeFirst() }
            line = line.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            if let rest = value(of: "Goal", in: line) {
                goal = rest
                section = .none
                continue
            }
            if let rest = value(of: "Steps", in: line) ?? value(of: "Priorities", in: line) {
                section = .steps
                if !rest.isEmpty, let step = parseStep(rest) { steps.append(step) }
                continue
            }
            if let rest = value(of: "Blockers", in: line) {
                section = .blockers
                if !rest.isEmpty, !isNone(rest) { blockers.append(rest) }
                continue
            }

            switch section {
            case .steps:
                if let doneWhen = value(of: "Done when", in: stripBullet(line)), !steps.isEmpty {
                    steps[steps.count - 1].doneWhen = doneWhen
                } else if let blocker = value(of: "Blockers", in: stripBullet(line)) ?? value(of: "Blocker", in: stripBullet(line)),
                          !steps.isEmpty {
                    // A blocker listed under a step names that step.
                    if !blocker.isEmpty, !isNone(blocker) { blockers.append("\(steps[steps.count - 1].title): \(blocker)") }
                } else if let body = stripNumber(line) ?? (line.hasPrefix("- ") ? String(line.dropFirst(2)) : nil),
                          let step = parseStep(body) {
                    steps.append(step)
                }
            case .blockers:
                // Blockers are bullets; prose after them (open questions) ends the section.
                let item = stripBullet(line)
                guard item != line else { section = .none; continue }
                if !item.isEmpty, !isNone(item) { blockers.append(item) }
            case .none:
                break
            }
        }
        guard !goal.isEmpty, !steps.isEmpty else { return nil }
        return ProjectPlan(goal: goal, steps: steps, blockers: blockers)
    }

    /// `Label: value` (case-insensitive) → value, else nil.
    private static func value(of label: String, in line: String) -> String? {
        guard line.count > label.count, line.lowercased().hasPrefix(label.lowercased()) else { return nil }
        let rest = line.dropFirst(label.count)
        guard rest.first == ":" else { return nil }
        return rest.dropFirst().trimmingCharacters(in: .whitespaces)
    }

    private static func parseStep(_ body: String) -> Step? {
        var text = body.trimmingCharacters(in: .whitespaces)
        var status = Step.Status.todo
        if text.hasPrefix("["), text.count >= 3, text[text.index(text.startIndex, offsetBy: 2)] == "]" {
            switch text[text.index(after: text.startIndex)] {
            case "x", "X": status = .done
            case "~": status = .started
            default: break
            }
            text = text.dropFirst(3).trimmingCharacters(in: .whitespaces)
        }
        var title = text
        var doneWhen = ""
        for separator in ["— Done when:", "– Done when:", "- Done when:", "(Done when:", "Done when:"] {
            if let range = text.range(of: separator, options: .caseInsensitive) {
                title = String(text[..<range.lowerBound])
                doneWhen = String(text[range.upperBound...])
                if separator.hasPrefix("("), doneWhen.hasSuffix(")") { doneWhen.removeLast() }
                break
            }
        }
        title = title.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "—–-:")))
        guard !title.isEmpty else { return nil }
        return Step(title: title, doneWhen: doneWhen.trimmingCharacters(in: .whitespaces), status: status)
    }

    private static func stripNumber(_ line: String) -> String? {
        let digits = line.prefix { $0.isNumber }
        guard !digits.isEmpty else { return nil }
        let rest = line.dropFirst(digits.count)
        guard let mark = rest.first, mark == "." || mark == ")" else { return nil }
        return rest.dropFirst().trimmingCharacters(in: .whitespaces)
    }

    private static func stripBullet(_ line: String) -> String {
        for bullet in ["- ", "* ", "• "] where line.hasPrefix(bullet) {
            return String(line.dropFirst(bullet.count)).trimmingCharacters(in: .whitespaces)
        }
        return line
    }

    private static func isNone(_ text: String) -> Bool {
        let word = text.lowercased().trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
        return ["none", "no blockers", "n/a", "nothing"].contains(word)
    }

    // MARK: Writing

    /// The `plan.md` text; `parse` reads it back unchanged.
    public var markdown: String {
        var lines = ["Goal: \(goal)", "", "Steps:"]
        for (index, step) in steps.enumerated() {
            let done = step.doneWhen.isEmpty ? "" : " — Done when: \(step.doneWhen)"
            lines.append("\(index + 1). [\(step.status.rawValue)] \(step.title)\(done)")
        }
        lines += ["", "Blockers:"]
        lines += blockers.isEmpty ? ["- None"] : blockers.map { "- \($0)" }
        return lines.joined(separator: "\n") + "\n"
    }

    public static func load(main: URL) -> ProjectPlan? {
        (try? String(contentsOf: url(main: main), encoding: .utf8)).flatMap(parse)
    }

    public func save(main: URL, keepOutOfGit: Bool = true) throws {
        _ = try PreFolder.prepare(main: main, keepOutOfGit: keepOutOfGit)
        try markdown.write(to: Self.url(main: main), atomically: true, encoding: .utf8)
    }

    /// The message that delegates a step to a chat: the step, its intended outcome, and the plan around it.
    public func delegationPrompt(for index: Int) -> String {
        let step = steps[index]
        func sentence(_ text: String) -> String {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            return trimmed.last.map { ".!?".contains($0) } == true ? trimmed : trimmed + "."
        }
        var text = "Work on step \(index + 1) of our plan: " + sentence(step.title)
        if !step.doneWhen.isEmpty { text += "\nIntended outcome — done when: " + sentence(step.doneWhen) }
        text += "\nGoal: \(goal)"
        if !blockers.isEmpty { text += "\nKnown blockers: " + blockers.joined(separator: "; ") }
        return text
    }
}
