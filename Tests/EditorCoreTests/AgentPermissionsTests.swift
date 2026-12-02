import Foundation
import Testing
@testable import EditorCore

struct AgentPermissionsTests {
    @Test func permissionMappingsAcrossProviders() {
        // Claude Code
        #expect(AgentPermissionManager.claudeMode(for: .plan) == .plan)
        #expect(AgentPermissionManager.claudeMode(for: .ask) == .manual)
        #expect(AgentPermissionManager.claudeMode(for: .acceptEdits) == .acceptEdits)
        #expect(AgentPermissionManager.claudeMode(for: .auto) == .auto)
        #expect(AgentPermissionManager.claudeDisallowedTools(for: .plan) == ["Edit", "Write", "NotebookEdit", "ExitPlanMode"])
        #expect(AgentPermissionManager.claudeDisallowedTools(for: .ask).isEmpty)
        #expect(AgentPermissionManager.claudeDisallowedTools(for: .acceptEdits).isEmpty)
        #expect(AgentPermissionManager.claudeDisallowedTools(for: .auto).isEmpty)

        // Codex
        #expect(AgentPermissionManager.codexSandbox(for: .plan, configured: .dangerFullAccess) == .readOnly)
        #expect(AgentPermissionManager.codexSandbox(for: .ask, configured: .workspaceWrite) == .workspaceWrite)
        #expect(AgentPermissionManager.codexSandbox(for: .auto, configured: .dangerFullAccess) == .dangerFullAccess)
        #expect(AgentPermissionManager.codexSandbox(for: .auto, configured: .readOnly) == .readOnly)
        #expect(AgentPermissionManager.codexApprovalPolicy(for: .plan) == .onRequest)
        #expect(AgentPermissionManager.codexApprovalPolicy(for: .ask) == .untrusted)
        #expect(AgentPermissionManager.codexApprovalPolicy(for: .acceptEdits) == .onRequest)
        #expect(AgentPermissionManager.codexApprovalPolicy(for: .auto) == .never)

        // Antigravity
        #expect(AgentPermissionManager.antigravityMode(for: .plan) == "plan")
        #expect(AgentPermissionManager.antigravityMode(for: .ask) == "default")
        #expect(AgentPermissionManager.antigravityMode(for: .acceptEdits) == "accept-edits")
        #expect(AgentPermissionManager.antigravityMode(for: .auto) == "auto")
    }

    @Test func fullAccessMapsToEachProvidersUnrestrictedMode() {
        #expect(AgentPermissionManager.claudeMode(for: .fullAccess) == .bypassPermissions)
        #expect(ClaudeLaunchOptions(permissionMode: .bypassPermissions).arguments().contains("bypassPermissions"))
        #expect(AgentPermissionManager.codexSandbox(for: .fullAccess, configured: .workspaceWrite) == .dangerFullAccess)
        #expect(AgentPermissionManager.codexApprovalPolicy(for: .fullAccess) == .never)
        #expect(AgentPermissionManager.antigravityMode(for: .fullAccess) == "auto")
    }

    @Test func sessionGrantKeyCoversTheSameProgram() {
        let git = AgentApprovalRequest(id: "1", kind: .command, toolName: "Bash", summary: "git status")
        let gitLog = AgentApprovalRequest(id: "2", kind: .command, toolName: "Bash", summary: "git log -3")
        let rm = AgentApprovalRequest(id: "3", kind: .command, toolName: "Bash", summary: "rm -rf build")
        let gitChained = AgentApprovalRequest(id: "5", kind: .command, toolName: "Bash", summary: "git status && rm -rf build")
        let cdChained = AgentApprovalRequest(id: "6", kind: .command, toolName: "Bash", summary: "cd sub && git status")
        let cdOther = AgentApprovalRequest(id: "7", kind: .command, toolName: "Bash", summary: "cd sub && rm -rf build")
        #expect(git.sessionGrantProgram == "git")
        #expect(git.sessionGrantKey == gitLog.sessionGrantKey)
        #expect(git.sessionGrantKey != rm.sessionGrantKey)
        #expect(gitChained.sessionGrantProgram == nil)
        #expect(gitChained.sessionGrantKey != git.sessionGrantKey)
        #expect(cdChained.sessionGrantProgram == nil)
        #expect(cdChained.sessionGrantKey != cdOther.sessionGrantKey)

        // Codex wraps shell commands in `/bin/zsh -lc '...'`; unwrap simple commands instead of keying on `/bin/zsh`.
        let codexTouch = AgentApprovalRequest(id: "8", kind: .command, toolName: "Command", summary: "/bin/zsh -lc 'touch a.txt'")
        let codexTouch2 = AgentApprovalRequest(id: "9", kind: .command, toolName: "Command", summary: "/bin/zsh -lc 'touch b.txt'")
        let codexRm = AgentApprovalRequest(id: "10", kind: .command, toolName: "Command", summary: "/bin/zsh -lc 'rm -rf build'")
        let codexCompound = AgentApprovalRequest(id: "11", kind: .command, toolName: "Command", summary: "/bin/zsh -lc 'touch a.txt && rm -rf build'")
        #expect(codexTouch.sessionGrantProgram == "touch")
        #expect(codexTouch.sessionGrantKey == codexTouch2.sessionGrantKey)
        #expect(codexTouch.sessionGrantKey != codexRm.sessionGrantKey)
        #expect(codexCompound.sessionGrantProgram == nil)
        #expect(codexCompound.sessionGrantKey != codexTouch.sessionGrantKey)

        let edit = AgentApprovalRequest(id: "4", kind: .fileEdit, toolName: "Edit", summary: "a.swift")
        #expect(edit.sessionGrantKey == "fileEdit:Edit")
    }

    @Test func codexAutoDescribesFullAccessInMenuAndChat() {
        let summary = AgentPermissionLevel.auto.summary(on: .codex, codexSandbox: .dangerFullAccess)
        #expect(summary.contains("outside the workspace"))
        #expect(ChatProvider.codex.descriptor.permissionsSummary(permission: .auto, codexSandbox: .dangerFullAccess)
            .contains(summary))
    }

    @Test func permissionSwitchesAnytimeProviderOnlyBeforeFirstMessage() {
        var session = ChatSession(id: "chat:1", title: "New Chat", provider: .claude)
        #expect(session.permission == .ask && session.detail == "Claude")
        session.permission = .acceptEdits
        session.model = "opus"
        session.effort = "high"

        let switchedToCodex = session.select(provider: .codex)
        #expect(switchedToCodex)
        #expect(session.permission == .acceptEdits)
        #expect(session.model == nil && session.effort == nil)
        #expect(session.detail == "Accept Edits · Codex")

        session.permission = .plan
        let switchedToAntigravity = session.select(provider: .antigravity)
        #expect(switchedToAntigravity)
        #expect(session.permission == .plan)

        session.pinSkill("plan")
        session.pinSkill("PLAN")
        #expect(session.pinnedSkills == ["plan"])
        session.send(ChatDraft(text: "Plan the release", permission: session.permission, skills: session.pinnedSkills))
        #expect(session.messages.last?.permission == .plan)
        #expect(session.messages.last?.skills == ["plan"])

        let switchedToClaude = session.select(provider: .claude)
        #expect(!switchedToClaude)
        session.permission = .auto
        #expect(session.provider == .antigravity && session.permission == .auto)
    }

    @Test func readOnlyCommandPolicyAllowsSafeInspectionAndRejectsMutations() {
        let allowed = [
            "ls -la",
            "git status",
            "git diff HEAD~1",
            "git -C Sources --no-pager log -n 5 --oneline",
            "GIT_PAGER=cat git show HEAD",
            "cd Sources && git diff | head -n 40",
            "rg 'foo' Sources/ 2>/dev/null",
            "ls nonexistent 2>&1",
            "find Sources -name '*.swift'",
            "sed -n '1,50p' Sources/EditorCore/AgentPermissions.swift",
            "git branch -a",
            "git tag --list",
            "git remote -v",
            "git stash list",
            "git config --get user.name",
            "gh pr diff 42",
            "gh auth status",
            "git remote -v show origin",
            "git symbolic-ref --short HEAD",
            "git symbolic-ref -q HEAD",
            "git branch -vv",
            "git tag -n5",
            "git config --show-origin --get user.name",
            "wc -l Package.swift",
        ]
        for cmd in allowed {
            #expect(ReadOnlyCommandPolicy.isReadOnlyCommand(cmd), "Expected allowed: \(cmd)")
        }

        let rejected = [
            "",
            "rm -rf build",
            "swift test",
            "git commit -m 'hi'",
            "git checkout main",
            "git branch -D old",
            "git tag v1.0",
            "git config user.name foo",
            "git -c core.fsmonitor=evil status",
            "git diff > diff.txt",
            "git diff >> diff.txt",
            "ls $(whoami)",
            "ls `whoami`",
            "echo \"$(rm x)\"",
            "git diff && rm x",
            "git diff | tee out.txt",
            "find . -delete",
            "find . -exec rm {} +",
            "sed -i '' 's/a/b/' file.txt",
            "rg --pre=sh foo",
            "fd -x rm",
            "sort -o out.txt in.txt",
            "env rm x",
            "GIT_PAGER='rm -rf /' git diff",
            "ls\nrm x",
            // Shell expansions that turn into a rejected flag after the check.
            "find . \"${X:--delete}\"",
            "find . $'-\\x64elete'",
            "sort $'-o' out in",
            "ls $HOME",
            // Allowed programs with write or exec options.
            "sed -n 1p -e 'w out' file",
            "sed -n 1p --expression='w out' file",
            "sort -uo out in",
            "sort --compress-program=sh in",
            "git grep -Osh foo",
            "git grep --open-files-in-pager=sh foo",
            "git branch -v newbranch",
            "uniq in out",
            "xxd in out",
            "tree -o out",
            // Programs from the repo instead of PATH.
            "./tools/cat README.md",
            "vendor/bin/git status",
            // Write forms behind read-looking options, and credential disclosure.
            "git remote -v rename origin upstream",
            "git remote --verbose add evil https://example.com/x.git",
            "git symbolic-ref HEAD refs/heads/other",
            "git symbolic-ref -d HEAD",
            "git symbolic-ref -qd HEAD",
            "git symbolic-ref --quiet --delete HEAD",
            "git branch --list -fD old",
            "git tag --list -fa v1",
            "git config --show-origin user.name foo",
            "gh auth status --show-token",
            "gh auth status -t",
        ]
        for cmd in rejected {
            #expect(!ReadOnlyCommandPolicy.isReadOnlyCommand(cmd), "Expected rejected: \(cmd)")
        }
    }
}
