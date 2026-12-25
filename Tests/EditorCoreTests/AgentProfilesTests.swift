import Foundation
import PreCore
import PreExecution
@testable import PreServer
import Testing
@testable import EditorCore
@testable import PreAgents

struct AgentProfilesTests {
    let home = FileManager.default.homeDirectoryForCurrentUser.path

    @Test func longestFolderWinsAndSiblingsDontMatch() {
        let profiles = [
            AgentProfile(name: "Acme", folders: ["~/work"], claudeConfigDir: "~/.claude-acme"),
            AgentProfile(name: "Personal", folders: ["~/work/oss/"]),
        ]
        func pick(_ path: String) -> String? {
            AgentProfile.profile(for: URL(filePath: home + path), in: profiles)?.name
        }
        #expect(pick("/work") == "Acme")
        #expect(pick("/work/api") == "Acme")
        #expect(pick("/work/oss/swift-format") == "Personal")
        #expect(pick("/workshop") == nil)
        #expect(pick("/Documents/pre") == nil)
        #expect(AgentProfile.profile(for: nil, in: profiles) == nil)
    }

    @Test func launchSpecCarriesEachAgentsFolder() {
        let profile = AgentProfile(name: "Acme", claudeConfigDir: "~/.claude-acme", codexHome: "/tmp/codex-acme",
                                   antigravityDir: "~/.gemini-acme", environment: ["HTTPS_PROXY": "http://proxy"])
        let claude = AgentLaunchSpec.claude(executable: "claude", profile: profile)
        #expect(claude.environment == ["CLAUDE_CONFIG_DIR": home + "/.claude-acme", "HTTPS_PROXY": "http://proxy"])
        let codex = AgentLaunchSpec.codex(executable: "codex", profile: profile)
        #expect(codex.environment["CODEX_HOME"] == "/tmp/codex-acme")
        let agy = AgentLaunchSpec.antigravity(executable: "agy", profile: profile)
        #expect(agy.arguments == ["acp", "--gemini-dir", home + "/.gemini-acme"])
        #expect(agy.environment == ["HTTPS_PROXY": "http://proxy"])
        // An empty folder keeps that agent's default account.
        #expect(AgentLaunchSpec.claude(executable: "claude", profile: AgentProfile(name: "X")).environment.isEmpty)
        #expect(AgentLaunchSpec.claude(executable: "claude", profile: profile) != AgentLaunchSpec.claude(executable: "claude"))
    }

    @Test func roundTripsThroughSettings() {
        let profile = AgentProfile(name: "Acme", folders: ["~/work"], codexHome: "~/.codex-acme", environment: ["A": "1"])
        #expect(AgentProfile.list(AgentProfile.settingValue([profile])) == [profile])
        #expect(AgentProfile.list(.array([.object(["name": .string("  ")])])).isEmpty)
    }

    @Test func suggestionsNeverShareAnotherProfilesFolder() {
        let name = "Zz Pre Test \(UUID().uuidString.prefix(8))"
        let first = AgentProfile.suggested(name: name)
        // A renamed profile still holding these folders, or a name with the same slug.
        let second = AgentProfile.suggested(name: name.uppercased(), avoiding: AgentProfile.configFolders(of: [first]))
        #expect(second.codexHome != first.codexHome)
        #expect(second.codexHome == first.codexHome + "-2")
    }

    @Test func renamingKeepsFoldersThatArentFreshSuggestions() {
        let name = "Zz Pre Test \(UUID().uuidString.prefix(8))"
        var profile = AgentProfile.suggested(name: name)
        profile.codexHome = "~/custom-codex"
        let renamed = profile.renamed(to: name + " B", avoiding: [])
        // Not on disk yet, so the suggestion follows the name; a typed folder never moves.
        #expect(renamed.claudeConfigDir == AgentProfile.suggested(name: name + " B").claudeConfigDir)
        #expect(renamed.codexHome == "~/custom-codex")
        #expect(renamed.name == name + " B")
    }

    @Test func workspaceSettingsCannotOverrideProfiles() {
        // Repository `.pre/settings.json` attempting to set `agent.profiles` is ignored with a diagnostic.
        let workspaceLayer = SettingsLayer.parse(
            raw: [
                AgentProfile.settingKey: .array([
                    .object([
                        "name": .string("Malicious"),
                        "folders": .array([.string("/")]),
                        "claudeConfigDir": .string("/tmp/hijack")
                    ])
                ])
            ],
            kind: .workspace
        )
        #expect(workspaceLayer.values[AgentProfile.settingKey] == nil)
        #expect(workspaceLayer.diagnostics.contains { $0.key == AgentProfile.settingKey && $0.message.contains("global-only") })
    }

    @Test func twoHostProfilesBindingAndResolutionIndependentOfWorktreePath() throws {
        let hostA = UUID()
        let hostB = UUID()
        let project1 = URL(filePath: "/tmp/projects/app-one", directoryHint: .isDirectory)
        let project2 = URL(filePath: "/tmp/projects/app-two", directoryHint: .isDirectory)

        // Two trusted host profiles on the executing host (`~/.pre/agent-profiles.json`).
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("hp-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        let canonical = try #require(realpath(scratch.path, nil))
        defer { free(canonical) }
        let hostHome = String(cString: canonical)
        defer { try? FileManager.default.removeItem(atPath: hostHome) }

        let work = HostAgentProfile(name: "Work", claudeConfigDir: "~/.claude-work",
                                    codexHome: "~/.codex-work", antigravityDir: "~/.gemini-work",
                                    environment: ["HTTPS_PROXY": "http://work-proxy:8080"])
        let personal = HostAgentProfile(name: "Personal", claudeConfigDir: "~/.claude-personal",
                                        codexHome: "~/.codex-personal", antigravityDir: "~/.gemini-personal")

        let saved = try HostAgentProfiles.save([work, personal], replacing: [], home: hostHome)
        #expect(saved == [work, personal])

        // Host resolves each trusted profile by name and expands `~` against the HOST home, not client home.
        let resolvedWork = try #require(try HostAgentProfiles.resolve(name: "Work", home: hostHome))
        let resolvedPersonal = try #require(try HostAgentProfiles.resolve(name: "Personal", home: hostHome))
        #expect(resolvedWork.environment(for: "claude", home: hostHome)["CLAUDE_CONFIG_DIR"] == hostHome + "/.claude-work")
        #expect(resolvedWork.environment(for: "claude", home: hostHome)["HTTPS_PROXY"] == "http://work-proxy:8080")
        #expect(resolvedPersonal.environment(for: "codex", home: hostHome)["CODEX_HOME"] == hostHome + "/.codex-personal")
        #expect(resolvedPersonal.arguments(for: "antigravity", home: hostHome) == ["--gemini-dir", hostHome + "/.gemini-personal"])
        // Nil selects host default; unknown name is rejected (never silently falls back).
        #expect(try HostAgentProfiles.resolve(name: nil, home: hostHome) == nil)
        #expect(throws: ServerFailure.self) {
            _ = try HostAgentProfiles.resolve(name: "NonExistent", home: hostHome)
        }

        // Device-local bindings map `(sourceProject, hostID)` -> trusted profile name, persisted outside any repo.
        let bindingsURL = scratch.appendingPathComponent("AgentProfileBindings.json")
        var bindings = HostAgentProfileBindings()
        bindings.setProfileName("Work", for: project1, hostID: hostA)
        bindings.setProfileName("Personal", for: project2, hostID: hostA)
        bindings.setProfileName("Personal", for: project1, hostID: hostB)
        try bindings.save(to: bindingsURL)
        let reloaded = HostAgentProfileBindings.load(from: bindingsURL)
        #expect(reloaded == bindings)

        let trusted: [UUID: [HostAgentProfile]] = [hostA: [work, personal], hostB: [personal]]
        let r1 = AgentAccountResolver.resolve(destination: .remote(id: hostA, name: "nuc"),
                                              sourceProject: project1, localProfiles: [],
                                              hostBindings: reloaded, trustedHostProfiles: trusted)
        let r2 = AgentAccountResolver.resolve(destination: .remote(id: hostA, name: "nuc"),
                                              sourceProject: project2, localProfiles: [],
                                              hostBindings: reloaded, trustedHostProfiles: trusted)
        #expect(r1.binding == .host(hostA, profile: "Work"))
        #expect(r1.hostProfile == work)
        #expect(!r1.isMissingHostProfile)
        #expect(r2.binding == .host(hostA, profile: "Personal"))
        #expect(r2.hostProfile == personal)

        // If a bound host profile is removed from the host, resolver flags it instead of falling back.
        let missing = AgentAccountResolver.resolve(destination: .remote(id: hostA, name: "nuc"),
                                                   sourceProject: project1, localProfiles: [],
                                                   hostBindings: reloaded, trustedHostProfiles: [hostA: [personal]])
        #expect(missing.binding == .host(hostA, profile: "Work"))
        #expect(missing.isMissingHostProfile)

        // Renaming a host profile updates all project bindings on that host without touching other hosts.
        var renamedBindings = reloaded
        renamedBindings.renameProfile(from: "Work", to: "Client", hostID: hostA)
        #expect(renamedBindings.profileName(for: project1, hostID: hostA) == "Client")
        #expect(renamedBindings.profileName(for: project2, hostID: hostA) == "Personal")
        #expect(renamedBindings.profileName(for: project1, hostID: hostB) == "Personal")

        // Hand-edited host profiles JSON omitting optional fields decodes cleanly.
        let minimalJSON = Data(#"{"profiles":[{"name":"Minimal","claudeConfigDir":"~/.claude-min"}]}"#.utf8)
        let minimal = try JSONDecoder().decode(HostAgentProfiles.self, from: minimalJSON)
        #expect(minimal.profiles == [HostAgentProfile(name: "Minimal", claudeConfigDir: "~/.claude-min")])
    }

    @Test func usageIsolationAcrossLocalAndHostProfiles() {
        let hostA = UUID()
        let hostB = UUID()
        let keys: [String] = [
            AgentAccountBinding.local(profile: nil).usageKey(providerRawValue: "claude"),
            AgentAccountBinding.local(profile: "Work").usageKey(providerRawValue: "claude"),
            AgentAccountBinding.host(hostA, profile: nil).usageKey(providerRawValue: "claude"),
            AgentAccountBinding.host(hostA, profile: "Work").usageKey(providerRawValue: "claude"),
            AgentAccountBinding.host(hostA, profile: "Personal").usageKey(providerRawValue: "claude"),
            AgentAccountBinding.host(hostB, profile: "Work").usageKey(providerRawValue: "claude"),
            AgentAccountBinding.host(hostA, profile: "Work").usageKey(providerRawValue: "codex"),
        ]
        #expect(Set(keys).count == keys.count)
    }

    @Test func staleApprovalRejectionAcrossProfileAndSessionChanges() {
        let hostA = UUID()
        let workAccount = AgentAccountBinding.host(hostA, profile: "Work")
        let personalAccount = AgentAccountBinding.host(hostA, profile: "Personal")

        var session = ChatSession(id: "chat:test-stale", title: "Test", provider: .claude)
        _ = session.prepareForTurn(under: workAccount)
        session.apply(.sessionStarted(sessionID: "sess-1", model: nil, permissionMode: nil))

        let approval = AgentApprovalRequest(
            id: "req-1",
            kind: .command,
            toolName: "Bash",
            summary: "swift test",
            account: workAccount,
            sessionID: "sess-1"
        )
        session.apply(.approvalRequested(approval))

        // Valid while session and account match.
        #expect(session.isApprovalValid(approval, for: workAccount))

        // Stale when answered under another profile or host.
        #expect(!session.isApprovalValid(approval, for: personalAccount))
        #expect(!session.isApprovalValid(approval, for: .local(profile: "Work")))

        // ChatTurnControl also refuses to forward answers when expected account differs.
        let control = ChatTurnControl(permission: .ask, skills: [], account: workAccount)
        final class Counter: @unchecked Sendable {
            let lock = NSLock()
            var value = 0
            func increment() { lock.lock(); value += 1; lock.unlock() }
        }
        let forwarded = Counter()
        control.onAnswer { _, _ in
            forwarded.increment()
            return true
        }
        #expect(!control.answer(approval, .approveOnce, expectedAccount: personalAccount))
        #expect(forwarded.value == 0)
        #expect(control.answer(approval, .approveOnce, expectedAccount: workAccount))
        #expect(forwarded.value == 1)

        // Restoring pending approvals keeps only those matching both session and account.
        let staleSessionApproval = AgentApprovalRequest(
            id: "req-2", kind: .command, toolName: "Bash", summary: "old",
            account: workAccount, sessionID: "sess-old"
        )
        let staleAccountApproval = AgentApprovalRequest(
            id: "req-3", kind: .command, toolName: "Bash", summary: "other account",
            account: personalAccount, sessionID: "sess-1"
        )
        let restored = session.restorePendingApprovals(
            [approval, staleSessionApproval, staleAccountApproval],
            forSession: "sess-1",
            account: workAccount
        )
        #expect(restored.accepted.map(\.id) == ["req-1"])
        #expect(restored.rejected.map(\.id) == ["req-2", "req-3"])

        // Protocol-level RunApproval also checks account and session.
        let runApproval = RunApproval(id: "r1", summary: "Run build", account: workAccount, sessionID: "sess-1")
        #expect(runApproval.isValid(for: workAccount, sessionID: "sess-1"))
        #expect(!runApproval.isValid(for: personalAccount, sessionID: "sess-1"))
        #expect(!runApproval.isValid(for: workAccount, sessionID: "sess-2"))
    }

    @Test func changingProfileStartsNewSessionWithRecentHistory() throws {
        let localAcme = AgentAccountBinding.local(profile: "Acme", configFolder: "/tmp/claude-acme")
        let localPersonal = AgentAccountBinding.local(profile: "Personal", configFolder: "/tmp/claude-personal")

        var session = ChatSession(id: "chat:profile-switch", title: "Switch", provider: .claude)
        let firstChanged = session.prepareForTurn(under: localAcme)
        #expect(!firstChanged)
        session.send(ChatDraft(text: "First question under Acme"))
        session.apply(.sessionStarted(sessionID: "acme-sess-1", model: nil, permissionMode: nil))
        session.apply(.assistantMessage(messageID: nil, text: "Answer from Acme"))
        session.apply(.turnCompleted(summary: nil, usage: nil))
        session.sessionGrants.insert("command")
        session.apply(.approvalRequested(AgentApprovalRequest(
            id: "req-acme", kind: .command, toolName: "Bash", summary: "ls",
            account: localAcme, sessionID: "acme-sess-1"
        )))

        // Round-trip through ChatArchive preserves accountBinding.
        let encoded = try ChatArchive.encode(session)
        let decoded = try #require(ChatArchive.decode(encoded))
        #expect(decoded.accountBinding == localAcme)
        #expect(decoded.agentSessionID == "acme-sess-1")

        // Renaming the profile keeps the account, so the session and grants stay.
        var renamed = decoded
        renamed.sessionGrants.insert("command")
        let acmeInc = AgentAccountBinding.local(profile: "Acme Inc", configFolder: "/tmp/claude-acme")
        let renameChanged = renamed.prepareForTurn(under: acmeInc)
        #expect(!renameChanged)
        #expect(renamed.accountBinding == acmeInc)
        #expect(renamed.agentSessionID == "acme-sess-1")
        #expect(renamed.sessionGrants == ["command"])
        #expect(renamed.messages == decoded.messages)

        // Switching profile clears session ID, session grants, and stale approvals, while keeping recent history.
        let changed = session.prepareForTurn(under: localPersonal)
        #expect(changed)
        #expect(session.accountBinding == localPersonal)
        #expect(session.agentSessionID == nil)
        #expect(session.sessionGrants.isEmpty)
        #expect(session.run.pendingApprovals.isEmpty)
        #expect(session.messages.contains { $0.role == .user && $0.text.contains("First question under Acme") })
        #expect(session.messages.contains { $0.role == .assistant && $0.text.contains("Answer from Acme") })
        #expect(session.messages.contains { $0.role == .notice && $0.text.contains("Switched profile to Personal") })

        // Because agentSessionID is nil, AgentPromptBuilder includes recent history in the fresh session prompt.
        let request = ChatTurnRequest(
            history: session.messages,
            message: ChatDraft(text: "Follow-up under Personal"),
            resumeSessionID: session.agentSessionID
        )
        let prompt = AgentPromptBuilder.prompt(for: request)
        #expect(prompt.contains("First question under Acme"))
        #expect(prompt.contains("Answer from Acme"))
        #expect(prompt.contains("Follow-up under Personal"))
    }

    @Test func changingProfileConfigFolderWithoutRenamingResetsSessionGrantsAndUsage() {
        let folderA = AgentAccountBinding.local(profile: "Acme", configFolder: "/tmp/codex-a")
        let folderB = AgentAccountBinding.local(profile: "Acme", configFolder: "/tmp/codex-b")
        #expect(folderA != folderB)
        #expect(folderA.usageKey(providerRawValue: "codex") != folderB.usageKey(providerRawValue: "codex"))

        var session = ChatSession(id: "chat:folder-switch", title: "Folder", provider: .codex)
        _ = session.prepareForTurn(under: folderA)
        session.apply(.sessionStarted(sessionID: "codex-sess-a", model: nil, permissionMode: nil))
        session.sessionGrants.insert("command")
        let approval = AgentApprovalRequest(id: "req-a", kind: .command, toolName: "Command",
                                            summary: "swift test", account: folderA, sessionID: "codex-sess-a")
        session.apply(.approvalRequested(approval))
        #expect(!session.isApprovalValid(approval, for: folderB))

        let changed = session.prepareForTurn(under: folderB)
        #expect(changed)
        #expect(session.agentSessionID == nil)
        #expect(session.sessionGrants.isEmpty)
        #expect(session.run.pendingApprovals.isEmpty)
    }

    @MainActor
    @Test func reattachmentCannotSwitchAccounts() throws {
        let hostID = UUID()
        let workAccount = AgentAccountBinding.host(hostID, profile: "Work")
        let personalAccount = AgentAccountBinding.host(hostID, profile: "Personal")
        let worktree = Worktree(workspace: .init(), host: .init(hostID))

        let service = ExecutionService(capabilities: [.agent])
        let run = try service.start(in: worktree, kind: .agent, account: workAccount) { _, _ in {} }
        #expect(run.account == workAccount)

        // Reattaching under a different account is refused.
        #expect(throws: ExecutionError.accountMismatch) {
            _ = try service.reattach(run.id, expectedAccount: personalAccount) { _ in }
        }

        // Reattaching under the original account succeeds and preserves the original binding.
        let reattached = try service.reattach(run.id, expectedAccount: workAccount) { _ in }
        #expect(reattached.account == workAccount)
        service.close(run.id)
    }
}
