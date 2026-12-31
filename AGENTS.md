# Working on the editor

The human’s current instruction defines scope. Consult `DESIGN.md` and `docs/archive/DESIGN-history.md` when needed. The completed MVP plan is archived in `docs/archive/plan-mvp/`. Check Pre for the current workspace plan when working on a planned step.

**Do not create a plan, add steps or log entries, or call `plan_submit` unless the human explicitly instructs you to.** When the human does ask to work with a plan, read and update it only through `pre-mcp` (`plan_summary`, `plan_get_current_state`, `plan_get_step`, `plan_list`, `plan_submit`), never by editing its JSON files; in Pre chats changes go through the normal proposal review, and flag any proposal still pending when you report. `DESIGN.md` and `docs/archive/DESIGN-history.md` stay ordinary repository files; edit them directly rather than copying their text into plan notes.

Use the matching .agents/skills directory when working on the editor, the process runner, agent sessions, source control, tasks, or the on-device model and unified input box. Codex and Claude sessions should follow these same project instructions. When you learn something durable about a tool or API (a flag that works, a parser quirk, an OS limitation), fold it into the relevant skill.

## Build and test

Do not install Xcode or add an Xcode project. Keep the Mac Swift package build on standalone Command Line Tools. For iPad SDK and simulator commands, use the existing Xcode installation with process-scoped `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`. Leave the system toolchain selection unchanged.

- `swift build` for code, and `scripts/test.sh` (not bare `swift test`) for `EditorCore` tests with Swift Testing. It passes the testing macro plugin explicitly, because bare `swift test` fails intermittently with "plugin for module 'TestingMacros' not found".
- **Skip tests by default.** Don't write or run tests for routine feature work, UI changes, settings, or straightforward wiring; rely on `swift build` and checking in Pre Dev instead. Add or run targeted tests (`scripts/test.sh --filter <names>`, never the full suite unless asked) only when a change touches agent CLI protocol parsers, permission/safety logic, or tricky state machines/refactors—or when the human asks. Wrap any test run in `timeout` (a few minutes at most); if it hangs or times out, don't wait or retry—report that and move on.
- `scripts/create-signing-cert.sh` once per Mac to create the "Pre Local Signing" identity.
- **Two apps.** The human works in the installed `~/Applications/Pre.app` (process `Pre`, bundle ID `dev.ccui.pre`), and agent chats may be running inside it. Agents build and test **Pre Dev**: `scripts/build-app.sh` assembles and signs `build/Pre Dev.app` (process `Pre Dev`, bundle ID `dev.ccui.pre.dev`, its own defaults and `~/Library/Application Support/Pre Dev/`, "Dev" Dock badge). Never quit, activate, script or capture `Pre`, and never run `scripts/install.sh` (it builds `Pre.app` and quits every running Pre); the human installs. Don't open this repo itself in Pre Dev, because both apps would share its `.pre/` folder (chats, proposals, settings); use the fixtures, a scratch folder or a separate `git worktree`.
- Check UI behavior in the bundled app, never with `swift run`. For a quick look: `open "build/Pre Dev.app" --args -PreSidebarFixture overflow` (fixtures: `midTask`, `overflow`, `minimal`; `workspace`, the default, shows the window's real entries; also in the Prototype menu), then `scripts/capture-window.sh build/screenshots/name.png [x,y,w,h]` (crop to the area you changed) and `swift scripts/scroll-sidebar.swift -300` to scroll the sidebar to its end. To open a workspace without clicking: ⇧⌘O, then ⇧⌘G, type the path and press Return twice (see the native-editor skill). Add `-NSQuitAlwaysKeepsWindows YES` to check window restoration. For any check that could start an agent CLI (chats with Claude, Codex or Antigravity), launch only with `scripts/open-fixture-app.sh <settings.json>`. It passes `-PreAgentFixturesOnly YES`, so chats run nothing but `fake-*` scripts, and it confirms with `ps` that Pre Dev received the arguments. After that, bring Pre Dev forward with System Events (`set frontmost of process "Pre Dev" to true`), never `tell application … to activate`, which can launch it without the arguments (2026-11-26 incident).
- **Check UI access first.** Before any UI check, run `swift scripts/ui-access.swift` and `pgrep -lf "MacOS/Pre Dev"`. With `accessibility=false`, clicks, keystrokes, System Events and the `ax-*`, `pointer` and `swipe` scripts all fail; with `screen=false`, so does `scripts/capture-window.sh`. Don't try them or look for a workaround: go straight to the in-app probe in the native-editor skill (`references/driving-and-capture.md`, "Without UI access"), and list real clicks, drags and gestures as needing a human check. The iPad simulator still launches and captures without either permission.
- **Remote test hosts.** Two SSH aliases are available for live checks: `nuc` (Linux x86_64) and `mac` (a separate Mac, macOS arm64, different account from this one). Use a remote host only when a change affects remote behavior that fixtures or localhost can't show, and pick the one that fits: `nuc` for Linux or general remote behavior, `mac` for macOS-specific host behavior over a real network or on another account. Run both only when the change could behave differently per platform (server packaging and install, process handling, paths, Git transfer, worktrees). `PRE_LIVE_ALIAS` selects the host (default `nuc`); see the process-runner skill. Remove any projects and files a check creates there.
- Another session may be running its own Pre Dev from a different checkout. Quitting by bundle ID, or waiting on `pgrep -x "Pre Dev"`, can hit that copy or never finish. Quit only yours: `pkill -f "$PWD/build/Pre Dev.app/Contents/MacOS"`, then wait at most 10 seconds for `pgrep -f` on the same path to find nothing. `scripts/open-fixture-app.sh` quits by bundle ID, so don't run it while another copy is up; use the separate probe copy instead. At the end of every agent task, quit your Pre Dev if it is running and verify it has exited before reporting completion.

## Working style

**Zero backward compatibility.** Pre is in pre-release development with no outside users. Write **no** backward-compatibility code: no legacy file or format parsers, no deprecated key/field aliases or fallback decoders, no schema-migration code, no shims for earlier development builds, and no importers for old formats or this repo's own ad-hoc files. Replace old formats cleanly and delete the obsolete code. If this repo's own working files ever need a one-time conversion, do it outside the app (manually or with a throwaway script deleted immediately after) — never inside `EditorCore` or `Pre`. Don't propose any of this in plan steps, completion checks or designs either. This rule overrides any plan step, log note or skill that asks for compatibility, migration or importing old formats: if you find one, point it out to the human and correct the plan instead of building it.

Work in small increments that someone can try through the app. Before editing, identify the user action and the observable result. Keep non-UI logic in `EditorCore` by default. Extract portable code where shared execution or platform dependencies require it. Add unit tests only when the logic genuinely warrants them (parsers, permissions, tricky state). Exercise the path when warranted, and distinguish tested behavior from anything left untested or still needing a human at the Mac, an account, or human judgment.

**Keep bug fixes fast and proportional.** Once you confirm a clear root cause, stop exploring unrelated code and apply the minimal fix immediately. Check imports and visibility before building so tests compile on the first try. Match verification to the change: don't launch Pre Dev or iPad simulator probes for pure `EditorCore` logic or persistence fixes that `swift build` (plus `scripts/build-ipad-sim.sh` when iOS code is touched) and a targeted unit test already verify; reserve app and simulator runs for UI, lifecycle, or integration behavior that builds and unit tests can't show. If a verification probe fails to launch or produce output twice, stop and report instead of retrying in loops.

**Consider both Mac and iPad for every UI change.** When a change applies to both apps, make it in both in the same step, putting shared wording and views in `PreWorkspaceUI`, and build and check both. If it applies to only one, say why in the final reply.

**Prefer contemporary native macOS controls.** Use a labeled switch for an immediately applied on/off preference. Reserve old-style checkbox lists for interactions that specifically require them. Give scrollable pickers the full panel width and inset their contents so the scrollbar tracks the trailing edge.

Keep visual checking cheap: measure with logs and System Events before looking at screenshots, read each cropped capture once, and never run rapid back-to-back `screencapture` bursts (Cortex XDR `pmd` kills the host IDE/terminal process tree). After three build-and-look rounds on the same visual problem, stop, report what you tried, and ask the human; motion and feel are their call.

Commit only when the human asks. When asked, make one commit per verified step with the step name in the message.

**Keep a host worktree on its branch.** If `git rev-parse --absolute-git-dir` is under `~/.pre/projects/`, this checkout is Pre's one worktree for this branch on an execution host. Commit there only when the human asks, as anywhere else; the commit is unsigned and comes to their device as a fast-forward. Don't switch branches, rebase, amend or reset existing commits, push, or move or remove the worktree there: Pre then can't use the folder, or the two sides diverge and the human has to sort it out. Uncommitted changes are fine to leave; they show in **Changes** on their device.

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

When fixing, first check that each finding meets the bar above, and drop the ones that don't, saying why in one line. Fix with the smallest change, and don't add new state, persisted fields, retries or heuristics just to handle a rare case. A rare failure that shows a clear error the person can recover from (start a new chat, send again) is acceptable as it is. If the same area has already had two rounds of review fixes, stop and report any remaining concerns to the human.

## Agent CLIs (Claude Code, Codex, Antigravity)

While implementing the cloud agent integration (PLAN steps 18–20), **always ask the human with a confirm button (the AskUserQuestion tool or the client's equivalent) before you start any agent CLI process that talks to the provider or uses the account**, such as `claude -p`, `codex exec`, `codex app-server`, sign-in, or login-status probes (`claude auth status`, `codex login status`). Local commands that only print from the installed binary, such as `--version`, `--help` and offline schema generators (`codex app-server generate-json-schema`), are fine without asking (human, 2026-11-26), and so is Pre's own `--version` check for Settings › Tools. A standing permission mode such as bypass permissions does not count as confirmation. Each confirmation covers only the calls it names, so say in the question what you will run, with which prompt, and why a recorded fixture won't do.

Keep these calls as few as possible. Use recorded fixtures and fixture scripts first, reuse output you already captured (save it as a fixture), and batch what you need into one confirmed run instead of several. Tests and `scripts/test.sh` never spawn a real agent CLI. On-device AFM3 calls are not covered by this rule.

## Handoff

Do not add plan log entries or update plan state unless the human instructs you to. In your final reply, report what changed, the exact verification command or manual check and its observed result, and anything that still needs a human check at the Mac.

If the human explicitly asks to update an active plan via `plan_submit`, keep Current state to about 3 KB by replacing stale lines, archive older log entries once the active log grows past about 20 entries, and record the milestone, changes, verification, and any **Note** for future sessions.
