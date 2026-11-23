# Implementation handoff

## Current state

Keep this block short (about 3 KB): what the next agent needs today. Durable findings belong in `.agents/skills`, decided design in DESIGN.md, and history in the log below and in `docs/archive/HANDOFF.md` (planning through step 2e, plus the full old Current state).

- **Last verified step** — Step 7 is complete with Fetch, Pull and Push beside the branch menu in Changes (`GitRemote`, `GitOperation` in `EditorCore`). Pull and Push show the behind and ahead counts. A rejected push offers Pull or Force Push (with lease). A conflicted pull shows Merging or Rebasing with Abort, and Commit Merge. ⋯ › Commit & Push. 207 tests passed.
- **Next** — Begin PLAN.md step 8 (agent spike) with the agent-sessions and process-runner skills: run the installed `claude` and `codex` CLIs headless and record their event streams as fixtures (start, follow-up/resume, tool use, edits, permission requests, missing login, cancellation). Then define the common event model from those fixtures in `EditorCore` with tests. It works when `scripts/test.sh` replays each fixture through the model. Record the CLI versions and flags in HANDOFF.
- **Swipe-to-hide** — A committed left swipe on a persistent entry now latches a Hide button (Remove for a reference folder) instead of hiding at once, like Save/Discard on unsaved files (`SidebarSwipeActions` in `EditorCore`).
- **Sidebar opening** — Directional zoom committed in `1343f3e`; the stationary replacement fade was reverted. DESIGN.md §Interaction now recommends Core Animation for UI zoom-ins. `CoreAnimationCardOpener` opens panes with a subtle 92% → 100% zoom and up to 32 pt of slide along the clicked row’s direction on a quicker 0.14 s pane-opening spring; popups still grow from the row. Sidebar returns use 0.42 s for pane minimization and popup dismissal (including swipe release). A minimizing pane fades out over the first 45% of the return trip, reaching half its original width and height at fade-out. Normal-speed feel needs human judgment.
- **Plan additions** — PLAN step 18, merge conflict resolution (a conflict view with ours/theirs/both per region), added at the human's request at low priority; it doesn't change Next. The private GitHub repo is `icui/pre` (`origin`, SSH).
- **Verification budget** — Check UI with numbers before pictures, crop captures (`scripts/capture-window.sh out.png x,y,w,h`), and hand a visual problem to the human after three build-and-look rounds. See the native-editor skill. Quit Pre at the end of every agent task.
- **Decisions to keep** — Sidebar icons are all gray; color means state only (selection, focus, badges, Git status). No animation overshoots: every spring has bounce 0 (human's decision). The unified input box sits in the main area's title bar, with ⌘K to focus it and Esc to return focus. Esc and blank clicks go through `WorkspaceWindowModel.escape()`. Card content is never scaled above 1. Windows are one per main folder, with reference folders in `.pre/references.json`. Bundle ID `dev.ccui.pre`, signing identity "Pre Local Signing", deployment target macOS 26 (gate macOS 27 APIs with `#available`).
- **Toolchain** — macOS 27.2.1, Command Line Tools only, Swift 6.4.2, macOS SDK 27.2. `@State`, `@Entry` and `#Preview` don't compile here; see the native-editor skill. AFM3 findings live in the interface-intelligence skill.
- **Open questions** — The open questions in DESIGN.md (status bar and toolbar, per-entry first-open location, close confirmation, persistent entry order, Just type confirmation UI, terminal scope, and others). Split proportions are session-only; saving them in `.pre/main-area.json` has no step yet.

**Needs human check (carried forward)**
- Physical trackpad: left-swipe spring-back and the sidebar toggle settle without a bounce and still feel quick; a swipe after a drop still works (popup opening, fast-swipe zoom and expanding confirmed smooth on `main`).
- Proxy icon no longer flashes when collapsing the sidebar with a folder open.
- Disk sync with real agent or Git workflows against open buffers; the disk banner in light mode and in narrow popups.
- Marked text with an input method in a highlighted editor (candidate window and selection).
- Git colors in light mode (status letters, darkened cyan hunk headers and yellow commit line) and a sidebar file badge on a selected row (drawn white).
- Highlight colors on real projects in both appearances, especially the new teal (types, keys, links) and orange (attributes, decorators, `$VARS`, markers).
- Physical trackpad: left swipe on a persistent row (Changes, the main folder, a reference) latches a gray Hide (Remove) button and feels like the Save/Discard reveal.
- Changes view: the look of the Fetch/Pull/Push icons with counts at the right of the branch row, and the Merging row with its bordered Abort… button. A real authenticated remote (GitHub over HTTPS with the keychain, and an SSH key with a passphrase).
- Window dragging by the title bar (synthetic drags can't move windows).
- Settings window (`⌘,`) in light mode, and confirming Finder double-click launch on `~/Applications/Pre.app` shows no unexpected filesystem prompts.

## Log

Older entries are in `docs/archive/HANDOFF.md`.

## Step 7 · Fetch, pull and push · 2026-11-23

**Request** — "proceed step 7" (Next: explicit Fetch, Pull and Push, then Commit & Push).

**Design** — Three borderless icon buttons at the right of the branch row: Fetch (`fetch --all --prune`), Pull (↓ with the behind count) and Push (↑ with the ahead count). Help text names the upstream, or says where a branch without one will be published. Only one remote command runs at a time, and a spinner with "Pushing…" shows while it does. Pull merges (`--no-rebase`) unless the user set `pull.rebase`/`pull.ff`, in which case Git decides. A push rejected because the remote is ahead opens a sheet with Pull, Force Push (`--force-with-lease`, destructive) and Cancel. While Git is mid-merge or mid-rebase, a row reads "Merging · Resolve conflicts, then commit." with Abort… (confirmed), plus Continue for a rebase. The commit field fills with `MERGE_MSG`, and the button becomes Commit Merge, which works even if the resolution staged nothing new. Committing during a rebase is blocked, and Undo is hidden during either. The ⋯ menu has "<Commit title> & Push".

**Changed** — New `Sources/EditorCore/GitRemote.swift` (`GitRemote` arguments, `rejectedAsBehind`, `sshCommand`, `remotes`, and `GitOperation` probe, abort, continue and `mergeMessage`). `GitStatus` gains `upstream`, `ahead` and `behind`. `GitCommit.plan` takes `operation:`. `Sources/Pre/GitWorkspace.swift`: `GitWorkspace.remotes`, `operation`, `pushArguments` and `pushTarget`. Also `fetch()`, `pull()`, `push()`, `pushNow()` (the rejection sheet), `abortOperation()`, `continueOperation()` and `commit(thenPush:)`. `runGitAction` sets `GIT_EDITOR=true` and takes extra environment. Refresh reads `git remote` and the merge/rebase state. There is a new `RemoteButtons` view and an operation row. `WorkspaceWindow.swift`: `remoteAction` and `mergePrefill`. New `scripts/ax-press.swift`; `scripts/ax-menu.swift` takes an optional menu label. New `Tests/EditorCoreTests/GitRemoteTests.swift`.

**Verification** — `scripts/test.sh`: 207 tests passed. The 5 new ones run against a bare remote and two clones: publish, then push and pull from the other clone; a rejected push followed by a conflicting pull that ends in a merge commit with nothing new staged, then a push; with `pull.rebase=true`, a conflicting rebase is aborted and a force push with lease goes through; an unreachable remote; argument choice. In `build/Pre.app` with `/tmp/pre-remote/{remote.git,a,b}`, driven with `scripts/ax-press.swift`:
- Push sent `base` (the upstream had been configured before the remote branch existed).
- After a commit and push from `b`, Fetch showed ↓ 1, and Pull fast-forwarded `f.txt` to "from b".
- After a conflicting push from `b`, I typed "a edit" and chose ⋯ › Commit All & Push. It committed, the push was rejected, and the sheet showed Pull / Force Push / Cancel. Pull stopped on `UU f.txt`. The view showed "Merging · Resolve conflicts, then commit." with Abort… and the field filled with "Merge branch 'main' of /tmp/pre-remote/remote". Commit Merge was disabled until Mark Resolved, then made merge `f879e96`, and Push sent it.
- After a shell amend, Push → Force Push put `d81d26c` on the remote.
- A new branch `feature` with no upstream: Push gave `feature...origin/feature`.
- With origin pointing at a missing path, Fetch and Push showed "fatal: '/tmp/pre-remote/gone.git' does not appear to be a git repository…", and the buttons stayed enabled.

Quit Pre and verified exit.

**Failed authentication and conflicts (PLAN note)** — Nothing ever prompts.
- HTTPS to a missing GitHub repo failed within about 1 s with "fatal: could not read Username for 'https://github.com': terminal prompts disabled".
- SSH authenticated with the agent key and showed GitHub's "ERROR: Repository not found."
- An unknown host key under BatchMode fails at once with "Host key verification failed." (shell check with `UserKnownHostsFile=/dev/null`).
- Conflicts surface in the Conflicts group with the merge or rebase row described above.

**Needs human check** — See Current state (the look of the remote buttons and the Merging row, and real authenticated remotes). The Rebasing row and Continue were tested only in `EditorCore`, not in the app.

**Note**
- Before the fixes, the conflict error row showed only the fetch report, because Git prints CONFLICT to stdout; `pull --quiet` fixed it. Before the fixes, Undo was also offered mid-merge.
- There is no Stop for a hung network command yet, and remote-only branches still can't be checked out from the branch menu.
- A `scripts/test.sh --filter "A|B"` run once sat idle for 10 minutes with no git child running; the full run and a single-suite filter both finished in about 1 s. If a filtered run stalls, kill it and run the suites one at a time.
- PLAN.md still lists steps 5–7 under Remaining; they are all done.

**Next** — Step 8; see Current state.

## Step 7 · Commit modes · 2026-11-23

**Request** — Add commit modes to the commit box (amend, auto add, auto stage and so on), based on the most common usage patterns, in one intuitive design.

**Design** — Modelled on VS Code's smart commit, GitHub Desktop's undo, and the amend checkbox in Xcode, Fork, Tower and Sublime Merge. One button whose title and caption say exactly what it will do, including what is left out. Scope: Automatic (default: staged if anything is staged, else every tracked change; never sweeps in new files), Staged Only, All Tracked Changes (`commit --all`, "auto stage"), All Including New Files (`add --all` first, "auto add"). Amend fills an empty field with the last message (unchecking removes an unedited prefill). With Automatic it only adds staged files, so with nothing staged it rewords. The caption warns “Already pushed, so you’ll need to force push.” when the branch isn't ahead of its upstream. The ⋯ menu has Sign Off (`--signoff`) and Skip Hooks (`--no-verify`); active options are listed in the caption. After a commit, the caption reads “Committed abc1234. Undo”. Undo runs `reset --soft` to the previous HEAD (`update-ref -d HEAD` after a first commit), keeps the changes staged, and returns the message to the field (not after an amend). Options are kept for the window's session. DESIGN.md §Main area has a short **Committing** paragraph.

**Changed** — `Sources/EditorCore/GitCommit.swift`: `CommitScope`, `CommitOptions`, `CommitHead`, `CommitPlan`, `GitCommit.plan(message:status:options:head:)`, `undoArguments(previous:)` and `GitStatus.headIsPushed`. `Sources/Pre/GitWorkspace.swift`: `commit()` follows the plan, plus `setAmend(_:)`, `undoLastCommit()`, `MadeCommit`, `GitWorkspace.head` and the new `CommitBox` layout. `Sources/Pre/WorkspaceWindow.swift`: `commitOptions`, `lastCommit` and `amendPrefill`.

**Verification** — `scripts/test.sh`: 202 tests passed, including `commitScopesTakeInWhatTheySay`, `amendsRewordsAndUndoes` and `undoesTheFirstCommitAndReadsPushState`, all against real repos. In `build/Pre.app` with `/tmp/pre-cmodes`, with `u.txt` modified and `n.txt` new and nothing staged, the box showed “Automatic: All”, “Commit All” and “1 changed file, new files left out”. ⌘Return committed only `u.txt`. The caption showed “Committed cc57f6b. Undo”, and clicking Undo returned the branch to `base` with `u.txt` staged and “edit u” back in the field. After committing again, checking Amend filled “edit u” and the button became Amend. Replacing the text and pressing ⌘Return reworded the commit in place (`a95a65b edit u, reworded`). With an MM `u.txt`, the box read “Automatic: Staged” and “1 staged file, other changes left out”. Choosing All Including New Files showed “2 files, including 1 new”, and committing took `n.txt` plus the worktree `u.txt` (3), leaving the tree clean. Quit Pre and verified exit.

**Needs human check** — The look of the controls row (scope menu, Amend, ⋯, button) and the accent Undo link (changed after the last capture). Whether Automatic should be the default for you. Sign Off, Skip Hooks and the pushed-amend warning were tested only in `EditorCore`, not in the app.

**Note** — Once, `osascript … quit` returned but Pre kept running with no sheet. A second quit worked, and the cause is unknown. If a scripted quit hangs, retry the quit rather than waiting forever. Commit & Push belongs with the push work.

**Next** — Fetch, Pull and Push; see Current state. Add Commit & Push to the ⋯ menu once push exists.

## Step 7 · Delete branch · 2026-11-23

**Request** — Add deleting branches (it wasn't in PLAN step 7; now added there).

**Changed** — `Sources/EditorCore/GitBranch.swift`: `deleteArguments(_:force:)` (`branch -d|-D -- name`) and `failedAsUnmerged(_:)`. `listArguments` now uses `%(refname:lstrip=2)`, because `refname:short` gave `heads/work` when a tag shared the branch name, which broke switching to or deleting it. `Sources/Pre/GitWorkspace.swift`: `deleteBranch(_:)` and a Delete Branch submenu in the branch menu. The discard confirmation sheet became the shared `confirmDestructive`, with Cancel as the Return default. The Delete Anyway prompt clears the refused-delete error first so nothing stale shows after Cancel.

**Verification** — `scripts/test.sh`: 199 tests passed, including `listsAndDeletesBranchesRefusingUnmergedUntilForced` (a tag sharing a branch name, a merged delete, an unmerged refusal then `-D`, and the current branch refused for another reason). In `build/Pre.app` with `/tmp/pre-branches` (`main` current, `merged`, unmerged `work` plus a `work` tag), branch menu › Delete Branch › work: Cancel kept it. Delete showed “work” has commits that aren’t merged / Delete Anyway, and Cancel kept it with no error row. Repeating with Delete Anyway removed it. Deleting merged took one confirmation. `git branch` ended with only `main`. Quit Pre and verified exit.

**Needs human check** — Whether a submenu is the right place for delete, versus a context menu on each branch.

**Next** — Fetch, Pull and Push; see Current state.

## Step 7 · Create and switch branches · 2026-11-23

**Request** — "yes" to starting branches after commit.

**Changed** — New `Sources/EditorCore/GitBranch.swift`: `listArguments`/`names(_:)` (NUL-separated `for-each-ref`), `switchArguments(_:)` (`switch --no-guess -- <name>`) and `createArguments(_:)` (`switch --create`, nil for blank or dash-led names). In `Sources/Pre/GitWorkspace.swift`, `GitWorkspace.branches` is filled during `refreshGit`, `switchBranch(_:)` runs the switch, `newBranch()` shows an NSAlert sheet with a text field (Create/Cancel), and the Changes view's branch line is a borderless `Menu` with checked branch toggles, a divider and New Branch…. Ahead/behind text sits beside it in secondary color. New `scripts/ax-menu.swift` drives such menus.

**Verification** — `scripts/test.sh`: 198 tests passed, with two new ones (create `feature/x`, list, a switch blocked by a local edit, switch back; dash-led names rejected). In `build/Pre.app` with `/tmp/pre-branch`, the menu listed `main ✓` and New Branch…. Creating `feature` made `git branch --show-current` print `feature` and the menu showed `feature ✓`. Choosing `main` switched back. With `a.txt` committed differently on `feature` and edited locally on `main`, choosing `feature` showed Git's "would be overwritten by checkout … Aborting" in the error row, stayed on `main` and kept ` M a.txt`. Naming a branch `bad name` showed "fatal: 'bad name' is not a valid branch name" and created nothing. I quit Pre and checked that it exited. (A Pre the human launched during the session was quit under standing permission, so the new build could be checked.)

**Needs human check** — The look of the branch menu (icon plus chevron) above the commit box. Return in the New Branch sheet creating the branch (driven with Return here, so likely fine) and Esc cancelling. Switching with many branches (no search or scrolling yet).

**Note** — Only local branches are listed; checking out a remote-only branch waits for fetch/pull/push. No delete or rename. Detached HEAD shows `(detached) <oid>` in the menu label and nothing checked.

**Next** — Fetch, pull and push; see Current state.

## Step 7 · Commit from Changes · 2026-11-23

**Request** — Proceed on step 7 (Next: commit from the Changes view).

**Changed** — New `Sources/EditorCore/GitCommit.swift`: `arguments` (`commit --quiet --cleanup=whitespace -F -`), `message(_:)`, `blocker(message:status:)` (conflicts, nothing staged, blank message) and `isBlank(_:)`. In `Sources/Pre/GitWorkspace.swift`, `runGitAction` now returns success, `commit()` runs the commit and clears `commitMessage` only if it succeeded and the text didn't change in the meantime. `CommitBox` (a vertical text field up to 8 lines, a caption with the staged count or the blocker, and a Commit button with ⌘Return) sits under the branch line. `WorkspaceWindow.swift` holds `commitMessage`/`isCommitting` on the model, so the draft survives the view closing.

**Verification** — `scripts/test.sh`: 196 tests passed, including three new ones in `GitIndexCommandTests` (only staged files are committed and the message `-n #12 Fix` plus a body is kept as typed; blockers for unstaged-only and conflicted status; first commit). In `build/Pre.app` with `/tmp/pre-commit` (`staged.txt` staged, `unstaged.txt` unstaged), I opened Changes, typed `-n Commit staged only` and pressed ⌘Return. `git show --name-only HEAD` listed only `staged.txt`, `unstaged.txt` stayed ` M`, the field cleared to its placeholder, the caption read “Stage changes to commit.”, the badge went 2 → 1, and the sidebar listed the new commit above `base`. Then, with a pre-commit hook that exits 1 and `unstaged.txt` staged, typing `Second` and pressing ⌘Return showed “hook says no” in the error row, kept `Second` in the field and made no commit. I quit Pre and checked that it exited.

**Needs human check** — The commit box's look and placement above the groups. Multi-line entry (Return in the field, ⌥Return for a newline) wasn't exercised. ⌘Return when two Changes views are open (a pane and a popup) wasn't exercised.

**Note** — Messages aren't comment-stripped, so `#` lines are kept. No amend, sign-off or AI-prefilled message yet (prefill belongs to step 17 and stays user-confirmed).

**Next** — Branches; see Current state.

## Step 7 · Discard with confirmation · 2026-11-23

**Request** — Continue step 7: discard changes with confirmation.

**Changed** — New `Sources/EditorCore/GitDiscard.swift`: `restore(_:)` builds `git restore --worktree --` for tracked unstaged files (both paths for a worktree rename, skipping conflicts and untracked), `untracked(_:)` lists files to trash, `hunkArguments` reverses one hunk with `git apply -R -`, and `prompt(for:)`/`hunkPrompt(file:)` give the alert text. `Sources/Pre/GitWorkspace.swift` adds `discard(_:)`, `discardHunk(_:file:)` and a warning sheet with a destructive confirm button. Cancel is the Return default so Return never destroys work. UI: an `arrow.uturn.backward.circle` button and a Discard Changes… menu item on Unstaged/Untracked rows, Discard All… in those headers, and Discard Hunk… beside Stage Hunk in unstaged diffs, including the file card's Unstaged segment. Untracked files go through `FileManager.trashItem`; failures show in the Changes error row.

**Verification** — `scripts/test.sh`: 193 tests passed, including three new ones in `GitIndexCommandTests` (an MM file keeps its staged half and the untracked file is left alone, a single hunk is discarded, prompt text). In `build/Pre.app` with `/tmp/pre-discard` (`mm.txt` MM, `new.txt` untracked), the row's discard button showed “Discard changes to “mm.txt”?” / “Unstaged edits will be lost. Staged changes are kept.”. Cancel left `MM` with both diffs. Discard left `M ` with the file at its staged content, and the view refreshed. Untracked new.txt showed “Move to Trash” and left the status (listing `~/.Trash` isn't permitted from the terminal). Discard Hunk… in the Unstaged segment restored the file to its staged content. Quit Pre and verified exit.

**Needs human check** — That Return in the discard sheet cancels (set in code, not exercised). Whether the uturn icon beside the stage button reads clearly. That an open, unmodified editor on a discarded file reloads through disk sync.

**Note** — Discard never touches the index; Staged rows have no discard. Conflicted files are excluded.

**Next** — Commit from the Changes view; see Current state.

## Sidebar · Neutral icons · 2026-11-23

**Request** — The per-kind colors (orange Swift, purple chats, indigo builds) seemed arbitrary and confusing to new users.

**Changed** — Removed `SmartEntry.iconStyle`. `SmartEntryRow` draws every icon in `.secondary`, or white on an emphasized selection. DESIGN.md §Sidebar now says the symbol shape identifies the kind and color appears only for state.

**Verification** — `swift build` and `scripts/build-app.sh` passed. Opened `build/Pre.app --args -PreSidebarFixture midTask` and cropped the sidebar. Every icon was gray, while badges such as needs-you, the failed build and `M` kept their colors. Quit Pre and verified exit.

**Next** — Continue step 7 with discard confirmation and check Cancel and Discard against a partially staged file.

## Sidebar · Fixed icon colors · 2026-11-23

**Request** — Stop tying sidebar icon colors to the system accent color.

**Changed** — `SmartEntry.iconStyle` in `Sources/Pre/SmartEntrySidebar.swift` is now used in `SmartEntryRow`. Chats are purple, builds indigo and `.swift` files orange (matched on the URL, or the title when there's no URL). Everything else uses `.secondary` gray. Emphasized selection still draws icons white. The accent color remains for the selection pill, focus, drop targets and the needs-you badge. DESIGN.md §Sidebar records the rule.

**Verification** — `swift build` and `scripts/build-app.sh` passed. `open build/Pre.app --args -PreSidebarFixture midTask`, then cropped the sidebar to `build/screenshots/sidebar-icons.png`. Folders, Changes, terminal, commit and recently closed showed gray, chats purple, the build indigo, and Lexer.swift and Tokens.swift orange. Quit Pre and verified exit.

**Needs human check** — Whether the system purple for chats is too loud, and whether the orange Swift icon next to the orange `M` badge is acceptable. Light-mode colors weren't checked.

**Next** — Continue step 7 with discard confirmation and check Cancel and Discard against a partially staged file.

## Step 7b follow-up · Xcode-style flat file chooser · 2026-11-23

**Request** — Make the File/Unstaged/Staged chooser look more like the latest Xcode toolbar groups, without much shadow; mostly but not fully flat.

**Changed** — `FileModePicker` in `Sources/Pre/PopupLayer.swift` is now SwiftUI instead of `NSSegmentedControl`. It's a capsule (white in light mode, 7% white in dark mode) with a 0.5 pt separator edge and a 6% black shadow with a 1.5 pt radius. Each 34 × 24 pt symbol shows a gray `.fill.secondary` pill when selected and a quaternary fill on hover. A thin separator sets the temporary Comparison segment apart. Tooltips, accessibility labels and the selected trait remain. DESIGN.md wording updated.

**Verification** — `swift build` and `scripts/build-app.sh` passed. In a scratch repo `/tmp/pre-seg` with an MM file, opened mm.txt. File › Compare with Last Commit showed four segments with the separator (dark crop `build/screenshots/seg-dark.png`). Relaunched with `-NSRequiresAquaSystemAppearance YES`. Clicking the Staged button through Accessibility selected its pill (`build/screenshots/seg-light.png`). Quit Pre and verified exit.

**Needs human check** — Whether the dark-mode lift (7% white) and the light-mode shadow are the right strength, given that the white capsule sits on a white pane header in light mode.

**Next** — Continue step 7 with discard confirmation and check Cancel and Discard against a partially staged file.

## Step 7b follow-up · Native file-mode chooser · 2026-11-23

**Request** — Use Xcode as a reference for a more native file segment.

**Changed** — The shared pane and popup header in `Sources/Pre/PopupLayer.swift` uses a select-one AppKit segmented control with SF Symbols, per-segment tooltips and accessibility descriptions. The design reference is Apple’s [Xcode 27 editor-mode chooser at 1:40](https://developer.apple.com/videos/play/wwdc2026/258/?time=100). DESIGN.md records the presentation.

**Verification** — `scripts/build-app.sh` produced the signed bundle. Opened a scratch MM file from Changes. System Events reported File, Unstaged and Staged at 90 × 24 pt with Unstaged selected. Clicking Staged selected its segment and showed the staged edit. File › Compare with Last Commit selected the temporary fourth segment at 120 × 24 pt. Clicking File returned the editable text area. Inspected one crop via `scripts/capture-window.sh /tmp/pre-picker-toolbar.png 892,48,185,42`. Quit Pre and verified exit.

**Needs human check** — Whether the dashed and checked square icons communicate Unstaged and Staged at a glance.

**Next** — Continue step 7 with discard confirmation and check Cancel and Discard against a partially staged file.

## Design · Future file viewing modes · 2026-11-23

**Request and decision** — Recorded the preference for adding new file viewing modes to the file pane’s segmented control in DESIGN.md, with Staged and Unstaged as the precedent and Markdown preview as a future example.

**Verification** — Reviewed the file-pane paragraph and ran `git diff --check` successfully.

**Next** — Continue step 7 with discard confirmation and verify Cancel and Discard on a partially staged file.

## Step 7b follow-up · File view segments · 2026-11-23

**Request** — Unify file editing and staged/unstaged review in a segmented file card and keep the combined comparison in the File menu.

**Changed** — `FileViewMode` in EditorCore defines which segments appear. `PopupLayer.swift` renders the shared picker, `MainArea.swift` renders the selected representation and `WorkspaceWindow.swift` remembers the selection per file within the window. Hunk actions use the existing Git diff implementation. DESIGN.md records the file-card behavior.

**Verification** — `swift build`, `scripts/test.sh` (190 tests) and `scripts/build-app.sh` passed. In the signed bundle, clicked the Unstaged row of an MM file, then Stage Hunk. The same card showed “No unstaged changes.” and Git reported only staged edits. Clicked Staged, saw both added lines, invoked File › Compare with Last Commit, then clicked File and verified the editable text area returned. Clicked the Staged row and used its Open as Popup menu item, verifying the staged patch and picker in both placements. Quit Pre and verified exit.

**Needs human check** — Segment fit in very narrow split panes and popups.

**Note** — Comparison appears as a segment only while selected. Files outside the opened main folder still use the standalone Git diff. Markdown preview is a future representation.

**Next** — Add discard with confirmation in Changes. Verify Cancel preserves both diffs of an MM file and Discard removes only its unstaged edits in a scratch repo.

## Step 7b · Stage and unstage a hunk · 2026-11-23

**Request** — Proceed with the hunk-staging increment of step 7.

**Changed** — `GitHunkPatch` in EditorCore preserves the patch bytes for the selected hunk. The Staged and Unstaged diff views in `GitWorkspace.swift` send the patch to Git on stdin and refresh after completion. Buttons appear on complete text patches with supported file headers. Rename and mode-change patches keep their whole-file controls.

**Verification** — `swift build`, `scripts/test.sh` (189 tests), and `scripts/build-app.sh` passed. In the signed bundle, opened Changes and used the file row’s Open Unstaged Diff menu item on an MM file with two unstaged hunks. Pressed the first Stage Hunk button via Accessibility. The view refreshed to one button. `git status --short` remained MM, `git diff --cached` contained only the line 2 edit and `git diff` contained only the line 38 edit. Open Staged Diff showed one button. Pressed Unstage Hunk, saw “No differences.” and verified both edits remained in the worktree. Quit Pre and verified exit.

**Needs human check** — Hunk control spacing in narrow popups.

**Note** — Whole-file staging and the combined file preview retain their prior behavior.

**Next** — Implement discard with confirmation and check Cancel and Discard against an MM file with independent staged and unstaged edits.

## Step 2 follow-up · Try 50% minimize shrink · 2026-11-23

**Request / changes** — `MainAreaTree.popupCard` now sizes a minimizing pane independently of its slide toward the row. It reaches half width and height at the existing fade cutoff. Duration stays 420 ms.

**Verification** — `scripts/build-app.sh` built and signed the bundle; `git diff --check` passed. Numerically checked scale at start, halfway to fade-out, at fade-out, and at the row (100%, 75%, 50%, 50%). Normal-speed feel not visually checked.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Tune visible minimize shrink to 30% · 2026-11-23

**Request / changes** — Adjusted the minimize inset in `Sources/Pre/MainAreaTree.swift` so each dimension reaches 70% of its starting value at fade-out. The 420 ms duration and slide toward the row are unchanged.

**Verification** — `scripts/build-app.sh` built and signed the app; `git diff --check` passed. Shrink verified from the interpolation, not visually.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Increase pane minimize shrink · 2026-11-23

**Request / changes** — Doubled the minimizing pane’s inset in `MainAreaTree.popupCard`: by the existing fade cutoff, width and height have decreased by 14.4% instead of 7.2%. No timing, slide or popup changes.

**Verification** — `scripts/build-app.sh` built and signed the bundle; `git diff --check` passed. Normal-speed feel not visually checked; Pre verified exited.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Restore 420 ms sidebar returns · 2026-11-23

**Request / changes** — `SwipeController.minimizeView` and `dismissPopup` use the 420 ms spring duration and matching cleanup. Swipe dismissal retains release velocity using the same duration for SwiftUI and Core Animation. Opening stays at its previous speed; the pane minimize fade and geometry are unchanged.

**Verification** — `scripts/build-app.sh` built and signed `build/Pre.app`; `git diff --check` passed. No visual timing check; Pre verified exited.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Match pane minimize timing to opening · 2026-11-23

**Request / changes** — `SwipeController.minimizeView` now uses `Motion.paneOpen` and schedules cleanup with `Motion.paneOpenDuration`. Timing changes from 200 ms to 140 ms; shrink, fade and popup dismissal are unchanged.

**Verification** — `scripts/build-app.sh` built and signed the bundle. No new visual check for this timing-only adjustment; Pre verified exited.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Reduce the visible shrink on minimize · 2026-11-23

**Request / changes** — `MainAreaTree.popupCard` keeps the row center as the direct minimize destination but interpolates size toward 84% of the pane instead of the row’s dimensions. At the existing fade cutoff (45% travel), the pane is still 92.8% of its original size. Timing, slide, popup gestures and Reduce Motion are unchanged.

**Verification** — `scripts/build-app.sh` built and signed the app. In `open -n build/Pre.app --args -PreSidebarFixture minimal`, clicked Changes with `swift scripts/pointer.swift click 62 90`, pressed “Minimize to Sidebar” through Accessibility, then clicked the same row again. System Events reported the pane gone and then Changes back.

**Needs human check** — Normal-speed feel of the reduced zoom.

**Next** — Resume step 7 hunk staging as described in Current state.
