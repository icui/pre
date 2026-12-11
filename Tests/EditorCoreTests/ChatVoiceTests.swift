import EditorCore
import Testing

@Suite("ChatVoice")
struct ChatVoiceTests {
    @Test("Extracts <spoken> block and hides it from visible transcript")
    func extractsSpokenBlock() {
        let reply = """
        I updated `ChatSessions.swift` to fix the race condition.

        ```swift
        func apply(_ event: AgentEvent) {}
        ```

        <spoken>
        I fixed the race condition in ChatSessions. Want me to run the tests?
        </spoken>
        """
        let result = VoiceReplyExtraction.extract(from: reply)
        #expect(!result.visible.contains("<spoken>"))
        #expect(!result.visible.contains("</spoken>"))
        #expect(result.visible.contains("```swift"))
        #expect(result.spoken == "I fixed the race condition in ChatSessions. Want me to run the tests?")
        #expect(!VoiceReplyExtraction.needsAFMSummary(visibleText: result.visible, extractedSpoken: result.spoken))
    }

    @Test("Hides unclosed streaming <spoken> tag from visible output")
    func hidesStreamingSpokenTag() {
        let streaming = "Updated the parser.\n\n<spoken>I updated the par"
        let result = VoiceReplyExtraction.extract(from: streaming)
        #expect(result.visible == "Updated the parser.")
        #expect(result.spoken == nil)
    }

    @Test("Handles Unicode characters whose lowercased UTF-8 length differs")
    func unicodeSafeSpokenExtraction() {
        let reply = "İstanbul \u{0130} summary\n\n<SPOKEN>All done.</SPOKEN>"
        let result = VoiceReplyExtraction.extract(from: reply)
        #expect(result.visible == "İstanbul \u{0130} summary")
        #expect(result.spoken == "All done.")
    }

    @Test("Strips multiple <spoken> blocks and keeps backticked mentions intact")
    func stripsMultipleSpokenBlocks() {
        let reply = """
        Building now.

        <spoken>Building now.</spoken>

        Build succeeded. Uses `<spoken>` tags internally.

        <spoken>The build succeeded.</spoken>
        """
        let result = VoiceReplyExtraction.extract(from: reply)
        #expect(!result.visible.contains("</spoken>"))
        #expect(result.visible.contains("`<spoken>`"))
        #expect(result.visible.contains("Build succeeded."))
        #expect(result.spoken == "The build succeeded.")
    }

    @Test("Leaves <spoken> untouched inside fenced code blocks and multi-token inline code")
    func preservesSpokenTagsInCode() {
        let reply = """
        Wrap summaries in `<spoken>...</spoken>` at the end.

        ```swift
        guard let range = text.range(of: "<spoken>") else { return }
        ```

        This paragraph stays visible.

        <spoken>
        Code examples stay intact.
        </spoken>
        """
        let result = VoiceReplyExtraction.extract(from: reply)
        #expect(result.visible.contains("`<spoken>...</spoken>`"))
        #expect(result.visible.contains(#"text.range(of: "<spoken>")"#))
        #expect(result.visible.contains("This paragraph stays visible."))
        #expect(!result.visible.contains("Code examples stay intact."))
        #expect(result.spoken == "Code examples stay intact.")
    }

    @Test("Triggers AFM summary only for long or code-heavy replies without <spoken>")
    func needsAFMSummaryHeuristic() {
        #expect(!VoiceReplyExtraction.needsAFMSummary(visibleText: "Done! The build passed.", extractedSpoken: nil))
        #expect(VoiceReplyExtraction.needsAFMSummary(visibleText: "Here is the fix:\n```swift\nlet x = 1\n```", extractedSpoken: nil))
        let longText = String(repeating: "This is a detailed explanation of the architecture. ", count: 8)
        #expect(VoiceReplyExtraction.needsAFMSummary(visibleText: longText, extractedSpoken: nil))
    }

    @Test("Deterministic fallback strips code blocks and markdown")
    func deterministicFallback() {
        let reply = """
        ## Summary
        Updated [ChatVoice.swift](file:///tmp/ChatVoice.swift) to handle **approvals**.

        ```swift
        let secretCode = 42
        ```
        """
        let spoken = VoiceReplyExtraction.deterministicSpokenFallback(from: reply)
        #expect(!spoken.contains("secretCode"))
        #expect(!spoken.contains("```"))
        #expect(!spoken.contains("**"))
        #expect(spoken.contains("ChatVoice.swift"))
        #expect(spoken.contains("approvals"))
    }

    @Test("Matches approval and control voice commands safely by state")
    func voiceCommandMatching() {
        // Approval commands only match when an approval is actually pending.
        #expect(VoiceCommandMatcher.match("allow", awaitingApproval: false, isTurnRunning: false) == nil)
        #expect(VoiceCommandMatcher.match("allow", awaitingApproval: true, isTurnRunning: true) == .approveOnce)
        #expect(VoiceCommandMatcher.match("Allow for session.", awaitingApproval: true, isTurnRunning: true) == .approveForSession)
        #expect(VoiceCommandMatcher.match("deny!", awaitingApproval: true, isTurnRunning: true) == .deny)

        // Stop only matches when a turn is running.
        #expect(VoiceCommandMatcher.match("stop", awaitingApproval: false, isTurnRunning: false) == nil)
        #expect(VoiceCommandMatcher.match("stop", awaitingApproval: false, isTurnRunning: true) == .stopTurn)

        // Exit voice mode always matches.
        #expect(VoiceCommandMatcher.match("Exit voice mode.", awaitingApproval: false, isTurnRunning: false) == .exitVoiceMode)
        #expect(VoiceCommandMatcher.match("stop listening", awaitingApproval: false, isTurnRunning: true) == .exitVoiceMode)
    }

    @Test("Approval prompts read the whole command, or require a click")
    func approvalPromptsReadWholeCommand() {
        func prompt(_ command: String) -> (text: String, needsClick: Bool) {
            let request = AgentApprovalRequest(id: "1", kind: .command, toolName: "Bash", summary: command)
            return (VoiceToolProgressFormatter.approvalPrompt(for: request, providerName: "Claude"),
                    VoiceToolProgressFormatter.needsClickToAllow(request))
        }
        let short = prompt("git status && rm -rf build > out.txt")
        #expect(!short.needsClick)
        #expect(short.text.contains("git status and then rm -rf build redirect to out.txt"))

        let long = prompt("echo " + String(repeating: "a", count: 130) + " && rm -rf build")
        #expect(long.needsClick)
        #expect(long.text.contains("click Allow"))
        #expect(!long.text.contains("Say allow"))
    }

    @Test("Bundled voice skill loads in SkillCatalog.bundled")
    func bundledVoiceSkillLoads() {
        let voice = SkillCatalog.bundled.skills.first { $0.key == "voice" }
        #expect(voice != nil)
        #expect(voice?.body.contains("<spoken>") == true)
    }

    @Test("Echo filter ignores residual TTS echo while allowing user barge-in")
    func echoFilterAllowsBargeIn() {
        let spoken = "I updated the voice skill so the model knows messages come from speech recognition."
        #expect(VoiceEchoFilter.isLikelyEcho("the voice skill so", spokenText: spoken))
        #expect(VoiceEchoFilter.isLikelyEcho("updated the wise skill", spokenText: spoken))
        #expect(!VoiceEchoFilter.isLikelyEcho("stop", spokenText: spoken))
        #expect(!VoiceEchoFilter.isLikelyEcho("wait actually change that", spokenText: spoken))
        #expect(!VoiceEchoFilter.isLikelyEcho("can you add a voice picker", spokenText: spoken))
    }

    @Test("Matches spoken answers to agent question cards")
    func matchesUserInputQuestions() {
        let choiceQuestion = AgentUserInputQuestion(
            id: "q1",
            question: "Which diff layout should we use?",
            options: [
                AgentUserInputOption(value: "split", label: "Split"),
                AgentUserInputOption(value: "unified", label: "Unified")
            ],
            allowsMultiple: false,
            allowsOther: false
        )
        #expect(VoiceUserInputMatcher.match("option 1", for: choiceQuestion) == .answer(["split"]))
        #expect(VoiceUserInputMatcher.match("second", for: choiceQuestion) == .answer(["unified"]))
        #expect(VoiceUserInputMatcher.match("Let's go with unified.", for: choiceQuestion) == .answer(["unified"]))
        #expect(VoiceUserInputMatcher.match("cancel", for: choiceQuestion) == .cancel)
        #expect(VoiceUserInputMatcher.match("something unrelated", for: choiceQuestion) == .unmatched)

        let freeTextQuestion = AgentUserInputQuestion(
            id: "q2",
            question: "What should the branch be named?",
            options: [],
            allowsMultiple: false,
            allowsOther: true
        )
        #expect(VoiceUserInputMatcher.match("feature voice mode", for: freeTextQuestion) == .answer(["feature voice mode"]))
    }
}
