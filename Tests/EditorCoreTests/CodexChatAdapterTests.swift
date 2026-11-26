import Foundation
import Testing
@testable import EditorCore

@Suite struct CodexChatAdapterTests {
    let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/AgentSpike")

    @Test func catalogChoicesUseCodexModelAndEffortOnStartAndResume() throws {
        let cache = Data("""
        {"models":[
          {"slug":"internal","visibility":"hide"},
          {"slug":"visible","display_name":"Visible","visibility":"list","supported_reasoning_levels":[{"effort":"high"}]},
          {"slug":"visible","visibility":"list"}
        ]}
        """.utf8)
        let choices = AgentModelOption.codexModels(from: cache)
        #expect(choices == [AgentModelOption(value: "visible", displayName: "Visible", effortLevels: ["high"])])
        let choice = try #require(choices.first)
        let adapter = CodexChatAdapter(workingDirectory: folder)
        for thread in [nil, "existing"] as [String?] {
            let request = ChatTurnRequest(history: [], message: ChatDraft(text: "Hello"), resumeSessionID: thread,
                                          model: choice.value, effort: choice.effortLevels.first)
            let args = adapter.processRequest(for: request).arguments
            let index = try #require(args.firstIndex(of: "--model"))
            #expect(args[index + 1] == "visible")
            #expect(args.contains("model_reasoning_effort=high"))
        }
        #expect(AgentModelOption.codexModels(from: Data()).isEmpty)
    }

    @Test func editAndResume() async {
        let adapter = CodexChatAdapter(executable: folder.appending(path: "fake-codex.sh").path, workingDirectory: folder)
        var session = ChatSession(id: "chat:1", title: "Codex", provider: .codex)
        for prompt in ["Add spike", "Read the last line"] {
            let draft = ChatDraft(text: prompt)
            let request = ChatTurnRequest(history: session.messages, message: draft, resumeSessionID: session.agentSessionID)
            session.send(draft)
            for await event in adapter.stream(request) { session.apply(event) }
            #expect(session.agentSessionID == "01a20976-3548-7bf3-aec3-430d76b25fb5")
            #expect(!session.isRunning)
        }
        #expect(session.messages.contains { $0.text.contains("Edited /workspace/repo/hello.txt") })
        #expect(session.messages.last?.text == "spike")
    }

    @Test func readOnlyResumeAndFailures() async {
        var adapter = CodexChatAdapter(executable: folder.appending(path: "fake-codex.sh").path, workingDirectory: folder,
                                       sandbox: .dangerFullAccess, environment: { ["FAKE_CODEX_SIGNED_OUT": "1", "PATH": "/usr/bin:/bin"] })
        let request = ChatTurnRequest(history: [], message: ChatDraft(text: "Hello"), profile: .ask, resumeSessionID: "thread")
        let args = adapter.processRequest(for: request).arguments
        #expect(args.starts(with: ["exec", "--sandbox", "read-only", "resume"]))
        for expected in [AgentFailureKind.missingLogin, .missingExecutable] {
            var failure: AgentFailureKind?
            for await event in adapter.stream(request) {
                if case let .failed(kind, _) = event { failure = kind }
            }
            #expect(failure == expected)
            adapter.executable = folder.appending(path: "missing-codex").path
        }
    }
}
