import Foundation

/// Current phase of hands-free voice mode on an active chat pane.
public enum ChatVoicePhase: Equatable, Sendable {
    case idle
    case starting
    case listening
    case thinking
    case awaitingApproval(requestID: String, summary: String)
    case awaitingQuestion(requestID: String, prompt: String)
    case speaking
    case error(String)

    public var isActive: Bool {
        if case .idle = self { return false }
        return true
    }

    public var statusLabel: String {
        switch self {
        case .idle: "Off"
        case .starting: "Starting voice…"
        case .listening: "Listening…"
        case .thinking: "Agent working…"
        case .awaitingApproval: "Waiting for approval…"
        case .awaitingQuestion: "Waiting for your answer…"
        case .speaking: "Speaking…"
        case .error(let message): message
        }
    }
}

/// Bounded request for AFM3 to summarize an agent's reply into 1–3 spoken sentences
/// when the reply didn't include a `<spoken>...</spoken>` block and is too long or code-heavy to read verbatim.
public struct VoiceReplySummaryRequest: Equatable, Hashable, Sendable {
    public let userPrompt: String
    public let replyText: String
    public let editedFiles: [String]

    public init(userPrompt: String = "", replyText: String, editedFiles: [String] = []) {
        self.userPrompt = sanitizeSingleLine(userPrompt, maxLength: 300)
        self.replyText = VoiceReplyExtraction.prepareForSummary(replyText)
        self.editedFiles = Array(editedFiles.prefix(8))
    }
}

/// Extracts `<spoken>...</spoken>` blocks from assistant replies and builds speech-ready text.
public enum VoiceReplyExtraction {
    /// Splits an assistant message into the visible chat text (with all `<spoken>...</spoken>` blocks
    /// removed) and the optional spoken summary from the last closed `<spoken>...</spoken>` block.
    /// Fenced code blocks and inline code spans (such as `` `<spoken>...</spoken>` ``) are left intact.
    /// While streaming, an unclosed trailing `<spoken>...` tag outside code is hidden from `visible`
    /// so raw tags never flash.
    public static func extract(from text: String) -> (visible: String, spoken: String?) {
        var visible = ""
        visible.reserveCapacity(text.count)
        var lastSpoken: String?
        var index = text.startIndex
        var atLineStart = true

        while index < text.endIndex {
            // Skip fenced code blocks verbatim so `<spoken>` inside code or diffs is never stripped.
            if atLineStart, let fenceEnd = matchFencedCodeBlock(in: text, from: index) {
                visible.append(contentsOf: text[index..<fenceEnd])
                index = fenceEnd
                atLineStart = true
                continue
            }

            let ch = text[index]

            // Skip inline code spans (e.g. `<spoken>` or `<spoken>...</spoken>`) verbatim.
            if ch == "`" {
                let (spanEnd, endsAtNewline) = matchInlineCodeSpan(in: text, from: index)
                visible.append(contentsOf: text[index..<spanEnd])
                index = spanEnd
                atLineStart = endsAtNewline
                continue
            }

            if ch == "<",
               let openRange = text.range(of: "<spoken>", options: [.caseInsensitive, .anchored], range: index..<text.endIndex) {
                let contentStart = openRange.upperBound
                if let closeRange = text.range(of: "</spoken>", options: .caseInsensitive, range: contentStart..<text.endIndex) {
                    let spokenRaw = String(text[contentStart..<closeRange.lowerBound])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleaned = cleanForSpeech(spokenRaw)
                    if !cleaned.isEmpty {
                        lastSpoken = cleaned
                    }
                    index = closeRange.upperBound
                    atLineStart = false
                    continue
                } else {
                    // Unclosed tag (e.g., still streaming): hide the partial tag from visible output.
                    break
                }
            }

            visible.append(ch)
            atLineStart = (ch == "\n" || ch == "\r\n")
            index = text.index(after: index)
        }

        visible = visible.trimmingCharacters(in: .whitespacesAndNewlines)
        // If the entire reply was inside `<spoken>`, keep the text visible too so the chat isn't empty.
        if visible.isEmpty, let lastSpoken {
            visible = lastSpoken
        }
        return (visible, lastSpoken)
    }

    /// If `index` starts a Markdown fenced code block (up to 3 leading spaces + 3+ backticks/tildes),
    /// returns the index immediately after its closing fence line (or `text.endIndex` if still open).
    private static func matchFencedCodeBlock(in text: String, from start: String.Index) -> String.Index? {
        var cursor = start
        var spaces = 0
        while cursor < text.endIndex, text[cursor] == " ", spaces < 3 {
            cursor = text.index(after: cursor)
            spaces += 1
        }
        guard cursor < text.endIndex else { return nil }
        let fenceChar = text[cursor]
        guard fenceChar == "`" || fenceChar == "~" else { return nil }

        var fenceLen = 0
        while cursor < text.endIndex, text[cursor] == fenceChar {
            cursor = text.index(after: cursor)
            fenceLen += 1
        }
        guard fenceLen >= 3 else { return nil }

        // Advance to end of the opening fence line; backtick fences cannot contain backticks in the info string.
        while cursor < text.endIndex, text[cursor] != "\n", text[cursor] != "\r\n" {
            if fenceChar == "`", text[cursor] == "`" { return nil }
            cursor = text.index(after: cursor)
        }
        if cursor < text.endIndex {
            cursor = text.index(after: cursor)
        }

        // Scan subsequent lines until a matching closing fence or end of text.
        while cursor < text.endIndex {
            let lineStart = cursor
            var lineEnd = cursor
            while lineEnd < text.endIndex, text[lineEnd] != "\n", text[lineEnd] != "\r\n" {
                lineEnd = text.index(after: lineEnd)
            }
            let nextLineStart = lineEnd < text.endIndex ? text.index(after: lineEnd) : text.endIndex

            var p = lineStart
            var indent = 0
            while p < lineEnd, text[p] == " ", indent < 3 {
                p = text.index(after: p)
                indent += 1
            }
            var closeLen = 0
            while p < lineEnd, text[p] == fenceChar {
                p = text.index(after: p)
                closeLen += 1
            }
            if closeLen >= fenceLen {
                var trailingOnlySpaces = true
                while p < lineEnd {
                    if text[p] != " " && text[p] != "\t" {
                        trailingOnlySpaces = false
                        break
                    }
                    p = text.index(after: p)
                }
                if trailingOnlySpaces {
                    return nextLineStart
                }
            }
            cursor = nextLineStart
        }

        return text.endIndex
    }

    /// Matches a Markdown inline code span starting at a backtick run at `start`.
    /// Returns the end index (after the closing backticks, or after the opening run if unclosed).
    private static func matchInlineCodeSpan(in text: String, from start: String.Index) -> (String.Index, Bool) {
        var cursor = start
        var tickCount = 0
        while cursor < text.endIndex, text[cursor] == "`" {
            cursor = text.index(after: cursor)
            tickCount += 1
        }
        let openEnd = cursor
        while cursor < text.endIndex {
            if text[cursor] == "`" {
                var runLen = 0
                while cursor < text.endIndex, text[cursor] == "`" {
                    cursor = text.index(after: cursor)
                    runLen += 1
                }
                if runLen == tickCount {
                    return (cursor, false)
                }
            } else {
                cursor = text.index(after: cursor)
            }
        }
        return (openEnd, false)
    }

    /// Whether the reply should be summarized by AFM3 rather than spoken directly.
    public static func needsAFMSummary(visibleText: String, extractedSpoken: String?) -> Bool {
        if let extractedSpoken, !extractedSpoken.isEmpty { return false }
        let trimmed = visibleText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.contains("```") { return true }
        let cleaned = cleanForSpeech(trimmed)
        return cleaned.count > 240
    }

    /// Prepares a reply for AFM3 summarization within the 4096-token macOS 26 context budget.
    public static func prepareForSummary(_ text: String, maxCharacters: Int = 5500) -> String {
        let stripped = stripFencedCodeBlocks(extract(from: text).visible, replacement: "[code omitted]")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard stripped.count > maxCharacters else { return stripped }
        let headCount = Int(Double(maxCharacters) * 0.65)
        let tailCount = maxCharacters - headCount - 16
        let head = stripped.prefix(headCount)
        let tail = stripped.suffix(max(0, tailCount))
        return "\(head)\n…[trimmed]…\n\(tail)"
    }

    /// Deterministic fallback when AFM3 is unavailable or declines: strips code and markdown,
    /// returning 1–3 concise sentences suitable for `AVSpeechSynthesizer`.
    public static func deterministicSpokenFallback(from text: String, maxCharacters: Int = 320) -> String {
        let extracted = extract(from: text)
        if let spoken = extracted.spoken, !spoken.isEmpty { return spoken }
        let withoutCode = stripFencedCodeBlocks(extracted.visible, replacement: "")
        let cleaned = cleanForSpeech(withoutCode)
        guard !cleaned.isEmpty else {
            return extracted.visible.contains("```")
                ? "I shared the code in the chat."
                : ""
        }
        guard cleaned.count > maxCharacters else { return cleaned }
        let prefix = String(cleaned.prefix(maxCharacters))
        if let lastSentence = prefix.lastIndex(where: { $0 == "." || $0 == "!" || $0 == "?" }),
           prefix.distance(from: prefix.startIndex, to: lastSentence) > maxCharacters / 3 {
            return String(prefix[...lastSentence])
        }
        if let lastSpace = prefix.lastIndex(of: " ") {
            return String(prefix[..<lastSpace]) + "…"
        }
        return prefix + "…"
    }

    /// Strips markdown formatting so `AVSpeechSynthesizer` reads natural prose instead of punctuation.
    public static func cleanForSpeech(_ text: String) -> String {
        var result = text
        // Replace markdown links `[label](url)` with `label`.
        result = result.replacingOccurrences(
            of: #"\[([^\]]+)\]\([^\)]+\)"#,
            with: "$1",
            options: .regularExpression
        )
        // Strip leading markdown headings and bullet/number list markers.
        result = result.replacingOccurrences(
            of: #"(?m)^\s{0,3}(#{1,6}\s+|[-*+]\s+|\d+\.\s+|>\s+)"#,
            with: "",
            options: .regularExpression
        )
        // Remove inline backticks, bold/italic markers, and stray HTML tags.
        result = result.replacingOccurrences(of: "`", with: "")
        result = result.replacingOccurrences(of: "**", with: "")
        result = result.replacingOccurrences(of: "__", with: "")
        result = result.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        // Collapse whitespace and newlines into natural pauses.
        let paragraphs = result
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let joined = paragraphs.joined(separator: " ")
        return joined.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func stripFencedCodeBlocks(_ text: String, replacement: String) -> String {
        var output: [String] = []
        var inFence = false
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if !inFence && !replacement.isEmpty {
                    output.append(replacement)
                }
                inFence.toggle()
                continue
            }
            if !inFence {
                output.append(line)
            }
        }
        return output.joined(separator: "\n")
    }
}

/// Local deterministic voice commands handled immediately without calling an LLM.
public enum VoiceCommand: Equatable, Sendable {
    case approveOnce
    case approveForSession
    case deny
    case stopTurn
    case exitVoiceMode
}

public enum VoiceCommandMatcher {
    /// Matches short, unambiguous voice commands for approvals, stopping a turn, or exiting voice mode.
    public static func match(
        _ transcript: String,
        awaitingApproval: Bool,
        isTurnRunning: Bool
    ) -> VoiceCommand? {
        let normalized = normalize(transcript)
        guard !normalized.isEmpty else { return nil }

        let exitPhrases: Set<String> = [
            "exit voice mode",
            "stop voice mode",
            "end voice mode",
            "turn off voice mode",
            "close voice mode",
            "stop listening"
        ]
        if exitPhrases.contains(normalized) {
            return .exitVoiceMode
        }

        if awaitingApproval {
            let allowSessionPhrases: Set<String> = [
                "allow for session",
                "allow all",
                "always allow",
                "approve for session",
                "yes for session"
            ]
            if allowSessionPhrases.contains(normalized) {
                return .approveForSession
            }
            let allowOncePhrases: Set<String> = [
                "allow",
                "allow once",
                "approve",
                "yes",
                "yeah",
                "go ahead",
                "ok",
                "okay",
                "sure",
                "run it"
            ]
            if allowOncePhrases.contains(normalized) {
                return .approveOnce
            }
            let denyPhrases: Set<String> = [
                "deny",
                "no",
                "nope",
                "reject",
                "dont",
                "don't",
                "do not",
                "cancel",
                "stop"
            ]
            if denyPhrases.contains(normalized) {
                return .deny
            }
        }

        if isTurnRunning {
            let stopPhrases: Set<String> = [
                "stop",
                "cancel",
                "abort",
                "never mind",
                "nevermind",
                "stop that",
                "stop running"
            ]
            if stopPhrases.contains(normalized) {
                return .stopTurn
            }
        }

        return nil
    }

    private static func normalize(_ text: String) -> String {
        let lowered = text.lowercased()
        let allowed = lowered.unicodeScalars.map { scalar -> Character in
            if CharacterSet.alphanumerics.contains(scalar) || scalar == "'" || scalar == " " {
                return Character(scalar)
            }
            return " "
        }
        return String(allowed)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}

/// Formats brief, natural spoken cues for agent tool activity and approval requests.
public enum VoiceToolProgressFormatter {
    public static func cue(for event: AgentEvent) -> String? {
        switch event {
        case let .toolStarted(activity):
            let lower = activity.name.lowercased()
            if lower.contains("bash") || lower.contains("shell") || lower.contains("command") || lower.contains("exec") {
                let cmd = shortCommand(activity.summary)
                return cmd.isEmpty ? "Running a command." : "Running \(cmd)."
            }
            if lower.contains("edit") || lower.contains("write") || lower.contains("patch") {
                let file = shortFilename(activity.summary)
                return file.isEmpty ? "Editing a file." : "Editing \(file)."
            }
            if lower.contains("search") || lower.contains("grep") || lower.contains("find") {
                return "Searching the codebase."
            }
            return nil
        case let .fileEdited(edits):
            guard let first = edits.first else { return nil }
            let name = shortFilename(first.path)
            if edits.count == 1 {
                return name.isEmpty ? "Updated a file." : "Updated \(name)."
            }
            return "Updated \(edits.count) files."
        default:
            return nil
        }
    }

    public static func approvalPrompt(for request: AgentApprovalRequest, providerName: String) -> String {
        let action: String
        switch request.kind {
        case .command:
            if needsClickToAllow(request) {
                return "\(providerName) wants to run a long command, starting with \(shortCommand(request.summary)). "
                    + "Check it in the chat and click Allow, or say deny."
            }
            let cmd = spokenCommand(request.summary)
            action = cmd.isEmpty ? "run a command" : "run \(cmd)"
        case .fileEdit:
            let file = shortFilename(request.summary)
            action = file.isEmpty ? "edit a file" : "edit \(file)"
        case .tool:
            let clean = VoiceReplyExtraction.cleanForSpeech(request.summary)
            action = clean.isEmpty ? "use \(request.toolName)" : clean
        }
        return "\(providerName) wants to \(action). Say allow, allow for session, or deny."
    }

    /// Commands too long to read aloud in full can't be allowed by voice.
    public static func needsClickToAllow(_ request: AgentApprovalRequest) -> Bool {
        request.kind == .command && request.summary.count > 120
    }

    /// The whole command, with the operators speech would skip over spelled out.
    private static func spokenCommand(_ raw: String) -> String {
        var result = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for (symbol, words) in [("\n", ", then, "), ("&&", " and then "), ("||", " or else "), ("|", " pipe to "),
                                (";", ", then, "), (">>", " append to "), (">", " redirect to "),
                                ("<", " input from "), ("&", " ampersand "), ("*", " star "), ("`", " backtick ")] {
            result = result.replacingOccurrences(of: symbol, with: words)
        }
        return result.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    public static func userInputPrompt(
        for request: AgentUserInputRequest,
        questionIndex: Int,
        providerName: String
    ) -> String {
        guard request.questions.indices.contains(questionIndex) else { return "" }
        let question = request.questions[questionIndex]
        let questionText = VoiceReplyExtraction.cleanForSpeech(question.question)
        let prefix = questionIndex == 0 ? "\(providerName) asks: " : "Next question: "
        if question.options.isEmpty {
            return "\(prefix)\(questionText) Speak your answer, or say cancel."
        }
        let optionDescriptions = question.options.enumerated().map { idx, opt in
            "Option \(idx + 1): \(VoiceReplyExtraction.cleanForSpeech(opt.label))."
        }.joined(separator: " ")
        let tail = question.allowsOther
            ? "Say an option, speak your own answer, or say cancel."
            : "Say an option number or name, or say cancel."
        return "\(prefix)\(questionText) \(optionDescriptions) \(tail)"
    }

    private static func shortFilename(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let last = URL(fileURLWithPath: trimmed).lastPathComponent
        return last.isEmpty ? "" : last
    }

    private static func shortCommand(_ raw: String) -> String {
        let cleaned = VoiceReplyExtraction.cleanForSpeech(raw)
        guard !cleaned.isEmpty else { return "" }
        let words = cleaned.split(separator: " ").prefix(3).joined(separator: " ")
        return words.count > 40 ? String(words.prefix(40)) : words
    }
}

/// Defense-in-depth echo filter for full-duplex barge-in: distinguishes residual TTS speaker echo
/// from real user speech when the microphone remains live while Pre is speaking.
public enum VoiceEchoFilter {
    private static let interruptWords: Set<String> = [
        "stop", "wait", "cancel", "pause", "skip", "hey", "hold", "quiet", "shush"
    ]

    public static func isLikelyEcho(_ transcript: String, spokenText: String) -> Bool {
        let tWords = words(transcript)
        guard !tWords.isEmpty else { return true }
        let sWords = words(spokenText)
        guard !sWords.isEmpty else { return false }

        if tWords.count == 1 {
            let word = tWords[0]
            if interruptWords.contains(word) { return false }
            return sWords.contains(word)
        }

        if containsContiguousSubsequence(sWords, tWords) {
            return true
        }

        let spokenSet = Set(sWords)
        let matches = tWords.filter { spokenSet.contains($0) }.count
        return Double(matches) / Double(tWords.count) >= 0.75
    }

    private static func words(_ text: String) -> [String] {
        let lowered = text.lowercased()
        let cleaned = lowered.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        return String(cleaned).split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static func containsContiguousSubsequence(_ haystack: [String], _ needle: [String]) -> Bool {
        guard needle.count <= haystack.count else { return false }
        let limit = haystack.count - needle.count
        for start in 0...limit {
            if Array(haystack[start..<(start + needle.count)]) == needle {
                return true
            }
        }
        return false
    }
}

/// Result of matching a spoken utterance against an `AgentUserInputQuestion`.
public enum VoiceUserInputMatch: Equatable, Sendable {
    case answer([String])
    case cancel
    case unmatched
}

/// Matches spoken answers (option numbers, option labels, free text, or cancel) to agent question cards.
public enum VoiceUserInputMatcher {
    private static let cancelPhrases: Set<String> = [
        "cancel", "cancel question", "never mind", "nevermind", "skip", "dismiss"
    ]

    private static let ordinals: [(words: [String], index: Int)] = [
        (["1", "one", "first", "option 1", "option one", "number 1", "number one", "choice 1", "choice one"], 0),
        (["2", "two", "second", "option 2", "option two", "number 2", "number two", "choice 2", "choice two"], 1),
        (["3", "three", "third", "option 3", "option three", "number 3", "number three", "choice 3", "choice three"], 2),
        (["4", "four", "fourth", "option 4", "option four", "number 4", "number four", "choice 4", "choice four"], 3),
        (["5", "five", "fifth", "option 5", "option five", "number 5", "number five", "choice 5", "choice five"], 4),
        (["6", "six", "sixth", "option 6", "option six", "number 6", "number six", "choice 6", "choice six"], 5)
    ]

    public static func match(_ utterance: String, for question: AgentUserInputQuestion) -> VoiceUserInputMatch {
        let trimmed = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .unmatched }
        let normalized = normalize(trimmed)
        if cancelPhrases.contains(normalized) {
            return .cancel
        }

        if question.options.isEmpty {
            return .answer([trimmed])
        }

        // 1. Match option numbers / ordinals ("1", "option two", "first", etc.)
        for entry in ordinals where entry.index < question.options.count {
            if entry.words.contains(normalized) {
                return .answer([question.options[entry.index].value])
            }
        }

        // 2. Match exact option label/value
        for option in question.options {
            let labelNorm = normalize(option.label)
            let valueNorm = normalize(option.value)
            if !labelNorm.isEmpty && (normalized == labelNorm || normalized == valueNorm) {
                return .answer([option.value])
            }
        }

        // 3. Match option label/value contained in utterance (or utterance contained in label for 2+ chars)
        let matchedOptions = question.options.filter { option in
            let labelNorm = normalize(option.label)
            guard labelNorm.count >= 2 else { return false }
            return normalized.contains(labelNorm) || (normalized.count >= 3 && labelNorm.contains(normalized))
        }
        if question.allowsMultiple, !matchedOptions.isEmpty {
            return .answer(matchedOptions.map(\.value))
        }
        if matchedOptions.count == 1 {
            return .answer([matchedOptions[0].value])
        }

        // 4. Fall back to free-text if the question allows "Other"
        if question.allowsOther {
            return .answer([trimmed])
        }

        return .unmatched
    }

    private static func normalize(_ text: String) -> String {
        let lowered = text.lowercased()
        let cleaned = lowered.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        return String(cleaned).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
