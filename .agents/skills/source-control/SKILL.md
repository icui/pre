---
name: source-control
description: Use when implementing Git status, diffs, staging, commits, branches and remotes, or optional GitHub pull-request features through the gh CLI.
---

Git belongs to the window's main folder only; reference folders show no Git state even if they are repositories. Resolve the repository root for the main folder. In a non-repo folder, Git entries and badges are absent without errors. `.pre/` writes its own `.gitignore`, so it shouldn't appear in status; if it does, the setting that keeps it out of Git (`PreKeepDotPreOutOfGit`) was turned off. Parse machine-readable output: `git status --porcelain=v2 -z --branch` for status and NUL-delimited paths elsewhere. Track index and worktree changes separately, including when a file appears in both. Stage hunks by building a patch and applying it with `git apply --cached`. Pass `--` before paths. Discard only touches the worktree: `git restore --worktree` puts tracked files back to their index content (staged work survives), one hunk reverses with `git apply -R -` without `--cached`, and untracked files go to the Trash via `FileManager.trashItem` instead of `git clean`. Always confirm first, with Cancel as the Return default. Commit with `git commit --cleanup=whitespace -F -`, the message on stdin: it survives a leading dash or several lines, and `#123 Fix` isn't stripped as a comment. Clear the message only after Git succeeds, so a failing hook or missing identity keeps it. Test partial staging, renames, untracked files, a conflict, detached HEAD and paths beginning with a dash.

Run every Git command with `GIT_TERMINAL_PROMPT=0` and no stdin so a credential prompt fails fast instead of hanging, and show Git's message. Background refreshes also set `GIT_OPTIONAL_LOCKS=0` so they never fight a user's command for the index lock. Refresh on command completion, disk changes and window activation, coalescing bursts.

Keep GitHub state specific to the selected remote and host. Probe gh presence and `gh auth status --hostname <host>` separately. Use `--json` output for PR data, surface actionable command failures, and preserve the typed title and body if submission fails. Without gh, or when signed out, local Git must work unchanged. Exercise remote writes with a local bare Git remote or a fixture gh.

## In the sidebar and main area

`Changes` is a persistent smart entry with a change-count badge; file entries carry state badges; recent commits are non-persistent entries. The Git view, individual diffs and commits open as views or popups like any entry. Keep Git Changes (everything available to stage) distinct from an agent run's review (against the run's pre-run snapshot). Commit, push and PR actions are the human's: the on-device model may prefill a commit message or propose an action in the unified input box, but nothing runs without the user's confirmation. Pre never commits, pushes or opens a PR on an agent's or the model's behalf.

## Colors

Patches use git's `color.diff.*` defaults (added green, removed red, hunk headers cyan, `commit` yellow, file headers bold) via `GitPatchColors` and `GitColors`. Status letters are colored by letter, editor style, not by git's staged-green/unstaged-red columns (human's decision): M/T yellow, A/C/?? green, D red, R blue, unmerged red, via `GitStatusColors` and `GitStatusLabel`. Classify patch lines by header vs hunk state, not by prefix alone (`--- x` inside a hunk is a removed line).
