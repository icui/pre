# Working on the editor

Read the product intent in `PLAN.md`, Current state in `HANDOFF.md`, and their counterparts in the workspace plan at `docs/plan/` (via `pre-mcp` tools `plan_summary` and `plan_get_current_state`). Read the relevant step with `plan_get_step`. Consult `DESIGN.md` and the archived Markdown history when needed. The human’s current instruction defines scope. When asked to continue, follow Next.

Until step 22b, maintain both representations in the same task. Mirror changed goals, step instructions, checks, order and status between `PLAN.md` (including its completed-step archive) and the plan overview and steps. `DESIGN.md` and `docs/archive/DESIGN-history.md` stay ordinary repository files linked under the plan’s Docs; edit them directly and don’t copy their text into Doc notes. When completing or pausing a task, update Current state, Next and human checks in both places and add matching handoff and plan log entries. Reflect new decisions in both the handoff and plan decisions. Keep archived handoff entries archived in the plan. Use `pre-mcp`’s `plan_submit` for plan updates and the normal proposal review in Pre chats. Check the two versions agree before reporting completion, and flag any pending proposal.

Use the matching .agents/skills directory when working on the editor, the process runner, agent sessions, source control, tasks, or the on-device model and unified input box. Codex and Claude sessions should follow these same project instructions. When you learn something durable about a tool or API (a flag that works, a parser quirk, an OS limitation), fold it into the relevant skill rather than leaving it only in HANDOFF.md.

## Build and test

Do not install Xcode or add an Xcode project. The app is a Swift package built with the Command Line Tools, following `~/Documents/Popover`.

- `swift build` for code, and `scripts/test.sh` (not bare `swift test`) for `EditorCore` tests with Swift Testing. It passes the testing macro plugin explicitly, because bare `swift test` fails intermittently with "plugin for module 'TestingMacros' not found".
- **Never spend much time on tests.** Run only the tests your change touches, with `scripts/test.sh --filter <names>`, and don't run the full suite unless asked. Wrap the command in `timeout` (a few minutes at most). If it hangs or times out, don't wait or retry. Report that and move on.
- `scripts/create-signing-cert.sh` once per Mac to create the "Pre Local Signing" identity.
- **Two apps.** The human works in the installed `~/Applications/Pre.app` (process `Pre`, bundle ID `dev.ccui.pre`), and agent chats may be running inside it. Agents build and test **Pre Dev**: `scripts/build-app.sh` assembles and signs `build/Pre Dev.app` (process `Pre Dev`, bundle ID `dev.ccui.pre.dev`, its own defaults and `~/Library/Application Support/Pre Dev/`, "Dev" Dock badge). Never quit, activate, script or capture `Pre`, and never run `scripts/install.sh` (it builds `Pre.app` and quits every running Pre); the human installs. Don't open this repo itself in Pre Dev, because both apps would share its `.pre/` folder (chats, proposals, settings); use the fixtures, a scratch folder or a separate `git worktree`.
- Check UI behavior in the bundled app, never with `swift run`. For a quick look: `open "build/Pre Dev.app" --args -PreSidebarFixture overflow` (fixtures: `midTask`, `overflow`, `minimal`; `workspace`, the default, shows the window's real entries; also in the Prototype menu), then `scripts/capture-window.sh build/screenshots/name.png [x,y,w,h]` (crop to the area you changed) and `swift scripts/scroll-sidebar.swift -300` to scroll the sidebar to its end. To open a workspace without clicking: ⇧⌘O, then ⇧⌘G, type the path and press Return twice (see the native-editor skill). Add `-NSQuitAlwaysKeepsWindows YES` to check window restoration. For any check that could start an agent CLI (chats with Claude, Codex or Antigravity), launch only with `scripts/open-fixture-app.sh <settings.json>`. It passes `-PreAgentFixturesOnly YES`, so chats run nothing but `fake-*` scripts, and it confirms with `ps` that Pre Dev received the arguments. After that, bring Pre Dev forward with System Events (`set frontmost of process "Pre Dev" to true`), never `tell application … to activate`, which can launch it without the arguments (2026-11-26 incident).
- Quit Pre Dev with `osascript -e 'tell application id "dev.ccui.pre.dev" to quit'` and wait with `while pgrep -x "Pre Dev" >/dev/null; do sleep 0.3; done` before rebuilding. At the end of every agent task, quit Pre Dev if it is running and verify it has exited before reporting completion.

## Working style

**Zero backward compatibility.** Pre is in pre-release development with no outside users. Write **no** backward-compatibility code: no legacy file or format parsers, no deprecated key/field aliases or fallback decoders, no schema-migration code, no shims for earlier development builds, and no importers for old formats or this repo's own ad-hoc files. Replace old formats cleanly and delete the obsolete code. If this repo's own working files ever need a one-time conversion, do it outside the app (manually or with a throwaway script deleted immediately after) — never inside `EditorCore` or `Pre`. Don't propose any of this in plan steps, completion checks or designs either. This rule overrides any PLAN step, HANDOFF note or skill that asks for compatibility, migration or importing old formats: if you find one, point it out to the human and correct the plan instead of building it.

Work in small increments that someone can try through the app. Before editing, identify the user action and the observable result. Put logic that does not need UI in `EditorCore` with tests and fixture executables. Do not run tests on every code change; run them only when you believe the change needs testing. Exercise the path when warranted, and distinguish tested behavior from anything left untested or still needing a human at the Mac, an account, or human judgment.

**Prefer contemporary native macOS controls.** Use a labeled switch for an immediately applied on/off preference. Reserve old-style checkbox lists for interactions that specifically require them. Give scrollable pickers the full panel width and inset their contents so the scrollbar tracks the trailing edge.

Keep visual checking cheap: measure with logs and System Events before looking at screenshots, read each cropped capture once, and never run rapid back-to-back `screencapture` bursts (Cortex XDR `pmd` kills the host IDE/terminal process tree). After three build-and-look rounds on the same visual problem, stop, record what you tried under **Needs human check**, and ask the human; motion and feel are their call.

Commit only when the human asks. When asked, make one commit per verified step with the step name in the message.

Document each new or changed user-facing feature in the matching Markdown topic under `docs/help/` in the same step. Keep it short: say how to use the feature and what happens. Add a small example only when it helps. Each topic starts with a level-one title; use short paragraphs, section headings, and fenced examples.

List anything temporary you add (a prototype menu item, sample data, a debug or test switch) in `docs/TEMPORARY.md` in the same step, with its purpose and when to remove or hide it; remove the entry when the item goes.

## Reviews and bug fixes

**Raise only issues that actually matter.** A review is not a search for every imaginable edge case, and finding nothing is a good result. Report "No issues that matter" when that's the case. An issue matters only if it is one of these:

- A bug that someone using the app normally can plausibly hit, causing a wrong result, a crash, a hang, or lost work or messages.
- A safety hole, for example a read-only mode (Ask, Plan) that can write files or run commands, or a sandbox or approval that is bypassed.
- A broken rule from this file.

For each finding, give the concrete steps in the app that trigger it and what the person sees. If you can't write those steps, it isn't a finding. List at most five, most serious first.

Don't raise:

- Guesses about CLI behavior nobody has observed (error codes, message wording, JSON shapes). Handle those when a live check or recorded fixture shows them.
- Races or sequences that need several unlikely things to happen together (an expired session *and* a steer within the same second *and* a mode switch).
- Migration of chats, settings or archives written by earlier development builds. Pre has no outside users yet, so a stale dev chat can just be started again.
- Test-only imprecision, naming, style, comments, or "could be more uniform" refactors.
- New edge cases in code that a previous fix just added. Reviewing a fix means checking that it fixes its issue and doesn't break something that worked before.

When fixing, first check that each finding meets the bar above, and drop the ones that don't, saying why in one line. Fix with the smallest change, and don't add new state, persisted fields, retries or heuristics just to handle a rare case. A rare failure that shows a clear error the person can recover from (start a new chat, send again) is acceptable as it is. If the same area has already had two rounds of review fixes, stop. List any remaining concerns under **Needs human check** in HANDOFF.md and move on to Next.

## Agent CLIs (Claude Code, Codex, Antigravity)

While implementing the cloud agent integration (PLAN steps 18–20), **always ask the human with a confirm button (the AskUserQuestion tool or the client's equivalent) before you start any agent CLI process that talks to the provider or uses the account**, such as `claude -p`, `codex exec`, `codex app-server`, sign-in, or login-status probes (`claude auth status`, `codex login status`). Local commands that only print from the installed binary, such as `--version`, `--help` and offline schema generators (`codex app-server generate-json-schema`), are fine without asking (human, 2026-11-26), and so is Pre's own `--version` check for Settings › Tools. A standing permission mode such as bypass permissions does not count as confirmation. Each confirmation covers only the calls it names, so say in the question what you will run, with which prompt, and why a recorded fixture won't do.

Keep these calls as few as possible. Use recorded fixtures and fixture scripts first, reuse output you already captured (save it as a fixture), and batch what you need into one confirmed run instead of several. Tests and `scripts/test.sh` never spawn a real agent CLI. On-device AFM3 calls are not covered by this rule.

## Handoff

Append an entry to HANDOFF.md after each completed step and before pausing mid-step, and update the Current state block, keeping it to about 3 KB by replacing stale lines rather than adding to them. When the log grows past about 20 entries, move the older ones to the end of `docs/archive/HANDOFF.md`. Include the milestone, human request, changes and relevant paths, the exact verification command or manual interaction and its observed result, and any outstanding issue. Under **Needs human check**, list behavior only a person at the Mac can confirm. Under **Note**, capture decisions and constraints the next agent could otherwise miss. Under **Next**, write one instruction that can be pasted into a new session, including the starting point and how to tell when it works. For a partial step, make Next resume at the first unverified behavior.
